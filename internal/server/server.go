package server

import (
	"errors"
	"html/template"
	"io/fs"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"todo/internal/storage"
	"todo/internal/task"
	"todo/web"

	"github.com/google/uuid"
	"github.com/prometheus/client_golang/prometheus"
)

var (
	homeTmpl = template.Must(template.ParseFS(web.FS, "templates/home.html"))
	editTmpl = template.Must(template.ParseFS(web.FS, "templates/edit.html"))
)

// pageSize is how many tasks the home page shows at once.
const pageSize = 10

// maxURLLength is the longest request target (path plus query) the server accepts.
const maxURLLength = 128

// maxFormBytes is the largest form body a POST may send. The URL limit used
// to cap titles and descriptions when forms were GETs; this replaces it. It is
// in bytes after URL-encoding, so it leaves room for non-ASCII text.
const maxFormBytes = 4096

// Publisher sends task events to the queue. *queue.Producer satisfies it.
type Publisher interface {
	Publish(e task.EventMessage) error
}

// pageWindow is how many pages either side of the current one get a link.
const pageWindow = 2

// pageLink is one entry in the page navigation. A zero Number is a gap ("…").
type pageLink struct {
	Number  int
	URL     string
	Current bool
}

// homePage is the data the home template renders.
type homePage struct {
	Tasks    []task.Task
	Query    string // the search box contents; empty shows every task
	Page     int
	PrevPage int        // 0 when there is no previous page
	NextPage int        // 0 when there is no next page
	Pages    []pageLink // empty when everything fits on one page
}

// pageLinks lists the first and last pages plus window pages either side of
// current, with gaps between them. A gap that would hide a single page shows
// that page instead. Each link keeps the search query, if any.
func pageLinks(query string, current, last, window int) []pageLink {
	shown := func(p int) bool {
		return p == 1 || p == last || (p >= current-window && p <= current+window)
	}
	var links []pageLink
	for p := 1; p <= last; p++ {
		switch {
		case shown(p), shown(p-1) && shown(p+1):
			links = append(links, pageLink{Number: p, URL: homeURL(query, p), Current: p == current})
		case shown(p - 1):
			links = append(links, pageLink{}) // gap
		}
	}
	return links
}

// NewHandler returns the application's public HTTP routes, and registers
// their request metrics with reg. The metrics themselves are served by
// metrics.NewHandler, on a separate private port.
func NewHandler(store task.Store, pub Publisher, logger *slog.Logger, reg prometheus.Registerer) http.Handler {
	static, err := fs.Sub(web.FS, "static")
	if err != nil {
		panic(err) // the embedded directory is fixed at build time
	}

	metrics := newHTTPMetrics(reg)

	mux := http.NewServeMux()
	mux.Handle("/static/", http.StripPrefix("/static/", http.FileServer(http.FS(static))))
	mux.HandleFunc("/favicon.ico", faviconHandler)
	// Anything that changes data is POST only. A GET must be safe to repeat:
	// crawlers and link previews follow every link they see, and a GET delete
	// link let them delete tasks. A GET to a POST-only path falls through to
	// the catch-all and gets a 404.
	mux.HandleFunc("POST /delete/", deleteHandler(store, pub, logger))
	mux.HandleFunc("GET /edit/", editFormHandler(store, logger))
	mux.HandleFunc("POST /edit/", updateHandler(store, pub, logger))
	mux.HandleFunc("GET /{$}", homeHandler(store, logger))
	mux.HandleFunc("POST /{$}", createHandler(store, pub, logger))
	mux.HandleFunc("/", notFoundHandler)
	// The middleware sits outside limitURLLength, so the requests it rejects
	// are logged and counted too.
	return measureRequests(logRequests(limitURLLength(mux, logger), logger), metrics)
}

// readForm parses a POST body of at most maxFormBytes. On failure it has
// already written the error response, and the caller just returns.
func readForm(w http.ResponseWriter, r *http.Request, logger *slog.Logger) bool {
	r.Body = http.MaxBytesReader(w, r.Body, maxFormBytes)
	if err := r.ParseForm(); err != nil {
		if _, ok := errors.AsType[*http.MaxBytesError](err); ok {
			logger.Warn("form too large", "err", err)
			http.Error(w, "form too large", http.StatusRequestEntityTooLarge)
			return false
		}
		logger.Warn("bad form", "err", err)
		http.Error(w, "bad form", http.StatusBadRequest)
		return false
	}
	return true
}

// readTask reads the id-less task fields from a parsed form. The page's
// inputs are required, so a missing title is a hand-made request.
func readTask(w http.ResponseWriter, r *http.Request, logger *slog.Logger) (title, description string, ok bool) {
	title = r.PostFormValue("ftitle")
	if title == "" {
		logger.Warn("missing title")
		http.Error(w, "title is required", http.StatusBadRequest)
		return "", "", false
	}
	return title, r.PostFormValue("fdescription"), true
}

func createHandler(store task.Store, pub Publisher, logger *slog.Logger) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !readForm(w, r, logger) {
			return
		}
		title, description, ok := readTask(w, r, logger)
		if !ok {
			return
		}

		id, err := uuid.NewV7()
		if err != nil {
			logger.Error("generate id failed", "err", err)
			http.Error(w, "could not create task", http.StatusInternalServerError)
			return
		}
		if err := store.Create(id, title, description); err != nil {
			logger.Error("create failed", "err", err)
			http.Error(w, "could not create task", http.StatusInternalServerError)
			return
		}
		logger.Info("task created", "task_id", id)
		publish(pub, logger, task.EventMessage{
			Type: task.EventCreated,
			Task: task.Task{ID: id, Title: title, Description: description},
		})
		http.Redirect(w, r, "/", http.StatusSeeOther)
	}
}

func homeHandler(store task.Store, logger *slog.Logger) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		query := strings.TrimSpace(r.URL.Query().Get("q"))
		page, err := strconv.Atoi(r.URL.Query().Get("page"))
		if err != nil || page < 1 {
			page = 1
		}

		total, err := store.Count(query)
		if err != nil {
			logger.Error("count failed", "err", err)
			http.Error(w, "could not load tasks", http.StatusInternalServerError)
			return
		}

		// A page past the end goes to the last page; with no tasks that is page 1.
		lastPage := max(1, (total+pageSize-1)/pageSize)
		if page > lastPage {
			http.Redirect(w, r, homeURL(query, lastPage), http.StatusSeeOther)
			return
		}

		offset := (page - 1) * pageSize

		taskList, err := store.List(query, pageSize, offset)
		if err != nil {
			logger.Error("list failed", "err", err)
			http.Error(w, "could not load tasks", http.StatusInternalServerError)
			return
		}

		data := homePage{Tasks: taskList, Query: query, Page: page}
		if page > 1 {
			data.PrevPage = page - 1
		}
		if offset+pageSize < total {
			data.NextPage = page + 1
		}
		if lastPage > 1 {
			data.Pages = pageLinks(query, page, lastPage, pageWindow)
		}

		if err := homeTmpl.Execute(w, data); err != nil {
			logger.Error("render failed", "err", err)
		}
	}
}

// homeURL links to page of the home page, keeping the search query if any.
func homeURL(query string, page int) string {
	v := url.Values{"page": {strconv.Itoa(page)}}
	if query != "" {
		v.Set("q", query)
	}
	return "/?" + v.Encode()
}

func notFoundHandler(w http.ResponseWriter, r *http.Request) {
	http.Error(w, "404 - Page Not Found", http.StatusNotFound)
}

func faviconHandler(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusNoContent)
}

// parseID reads the task id from the form or query. A malformed id is the
// client's mistake, not a failure on our side: it goes back to the home page.
func parseID(w http.ResponseWriter, r *http.Request, idStr string, logger *slog.Logger) (uuid.UUID, bool) {
	id, err := uuid.Parse(idStr)
	if err != nil {
		logger.Warn("invalid task id", "task_id", idStr, "err", err)
		http.Redirect(w, r, "/", http.StatusSeeOther)
		return uuid.UUID{}, false
	}
	return id, true
}

func deleteHandler(store task.Store, pub Publisher, logger *slog.Logger) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !readForm(w, r, logger) {
			return
		}
		id, ok := parseID(w, r, r.PostFormValue("id"), logger)
		if !ok {
			return
		}

		err := store.Delete(id)
		if errors.Is(err, storage.ErrNotFound) {
			// Already gone: a stale tab or a second click. The user wanted it
			// deleted, and it is, so this is not an error. No event: the
			// delete that removed it published one.
			logger.Info("task already deleted", "task_id", id)
			http.Redirect(w, r, "/", http.StatusSeeOther)
			return
		}
		if err != nil {
			logger.Error("delete failed", "task_id", id, "err", err)
			http.Error(w, "could not delete task", http.StatusInternalServerError)
			return
		}
		logger.Info("task deleted", "task_id", id)
		publish(pub, logger, task.EventMessage{Type: task.EventDeleted, Task: task.Task{ID: id}})
		http.Redirect(w, r, "/", http.StatusSeeOther)
	}
}

func updateHandler(store task.Store, pub Publisher, logger *slog.Logger) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !readForm(w, r, logger) {
			return
		}
		id, ok := parseID(w, r, r.PostFormValue("id"), logger)
		if !ok {
			return
		}
		title, description, ok := readTask(w, r, logger)
		if !ok {
			return
		}

		if err := store.Update(id, title, description); err != nil {
			logger.Error("update failed", "task_id", id, "err", err)
			http.Error(w, "could not update task", http.StatusInternalServerError)
			return
		}
		logger.Info("task updated", "task_id", id)
		publish(pub, logger, task.EventMessage{
			Type: task.EventEdited,
			Task: task.Task{ID: id, Title: title, Description: description},
		})
		http.Redirect(w, r, "/", http.StatusSeeOther)
	}
}

func editFormHandler(store task.Store, logger *slog.Logger) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := parseID(w, r, r.URL.Query().Get("id"), logger)
		if !ok {
			return
		}

		t, err := store.Get(id)
		switch {
		case errors.Is(err, storage.ErrNotFound):
			// A stale link or a typed URL: the client's mistake, not ours.
			logger.Warn("task not found", "task_id", id)
			http.Error(w, "task not found", http.StatusNotFound)
			return
		case err != nil:
			logger.Error("get failed", "task_id", id, "err", err)
			http.Error(w, "could not load task", http.StatusInternalServerError)
			return
		}

		data := struct {
			ID   uuid.UUID
			Task task.Task
		}{id, t}

		if err := editTmpl.Execute(w, data); err != nil {
			logger.Error("render failed", "err", err)
		}
	}
}

// publish queues e after the store write has already succeeded, without
// waiting for Kafka, so a Kafka outage never blocks a request. A failure is
// only logged: the task is saved, so the request still succeeds, but the
// event is lost and the task gets no recommended steps. That loss is
// accepted; an outbox table would close it (removed as not worth its cost).
func publish(pub Publisher, logger *slog.Logger, e task.EventMessage) {
	if err := pub.Publish(e); err != nil {
		logger.Error("publish failed", "type", e.Type, "task_id", e.Task.ID, "err", err)
	}
}
