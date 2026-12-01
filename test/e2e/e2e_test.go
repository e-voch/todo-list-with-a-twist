package e2e

import (
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strings"
	"testing"
	"time"
)

// baseURL is where the app under test is listening. Set E2E_BASE_URL to test
// a deployment other than local docker compose, e.g. the app on Nomad.
var baseURL = func() string {
	if u := os.Getenv("E2E_BASE_URL"); u != "" {
		return strings.TrimRight(u, "/")
	}
	return "http://localhost:8080"
}()

func TestHomePage(t *testing.T) {
	resp, err := http.Get(baseURL + "/")
	if err != nil {
		t.Fatalf("is the app running at %s? (make up, or set E2E_BASE_URL): %v", baseURL, err)
	}
	defer closeBody(resp)

	if resp.StatusCode != http.StatusOK {
		t.Errorf("status = %d, want %d", resp.StatusCode, http.StatusOK)
	}
}

func createTask(t *testing.T, title string) string {
	t.Helper()
	// PostForm follows the 303 back to the home page, hence the 200 below.
	resp, err := http.PostForm(baseURL+"/", url.Values{"ftitle": {title}, "fdescription": {"some description"}})

	if err != nil {
		t.Fatalf("create task: %v", err)
	}
	defer closeBody(resp)

	if resp.StatusCode != http.StatusOK {
		t.Errorf("status = %d, want %d", resp.StatusCode, http.StatusOK)
	}

	body := searchPage(t, title)
	if !listed(body, title) {
		t.Errorf("searching for the new task %q does not list it", title)
	}
	return body
}

// searchPage returns the home page filtered by query. Tests search for their
// task's unique title, so it is found however many other tasks there are.
func searchPage(t *testing.T, query string) string {
	t.Helper()
	resp, err := http.Get(baseURL + "/?" + url.Values{"q": {query}}.Encode())
	if err != nil {
		t.Fatalf("search for %q: %v", query, err)
	}
	defer closeBody(resp)

	if resp.StatusCode != http.StatusOK {
		t.Errorf("search status = %d, want %d", resp.StatusCode, http.StatusOK)
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	return string(body)
}

// listed reports whether body lists a task with this title. A plain
// strings.Contains is not enough: a search page also shows the query itself.
func listed(body, title string) bool {
	return strings.Contains(body, "<span>"+title+" : ")
}

func findTaskID(t *testing.T, body, title string) string {
	t.Helper()
	re := regexp.MustCompile(regexp.QuoteMeta(title) + `[^<]*</span>\s*<a href="/edit/\?id=([0-9a-f-]+)"`)
	m := re.FindStringSubmatch(body)
	if m == nil {
		t.Fatalf("task %q not found on the home page", title)
	}
	return m[1]
}

func TestHomePageCreate(t *testing.T) {
	title := fmt.Sprintf("delete-test-%d", time.Now().UnixNano())

	createTask(t, title)
}

func TestNotFound(t *testing.T) {
	resp, err := http.Get(baseURL + "/nope")
	if err != nil {
		t.Fatalf("is the app running at %s? (make up, or set E2E_BASE_URL): %v", baseURL, err)
	}
	defer closeBody(resp)

	if resp.StatusCode != http.StatusNotFound {
		t.Errorf("status = %d, want %d", resp.StatusCode, http.StatusNotFound)
	}
}

func TestDeleteTask(t *testing.T) {
	title := fmt.Sprintf("delete-test-%d", time.Now().UnixNano())
	body := createTask(t, title)
	id := findTaskID(t, body, title)

	// A GET must not delete: crawlers follow links. It falls through to the 404.
	resp, err := http.Get(baseURL + "/delete/?id=" + id)
	if err != nil {
		t.Fatalf("GET delete: %v", err)
	}
	closeBody(resp)
	if !listed(searchPage(t, title), title) {
		t.Fatalf("a GET to /delete/ deleted task %q", title)
	}

	resp, err = http.PostForm(baseURL+"/delete/", url.Values{"id": {id}})
	if err != nil {
		t.Fatalf("delete task: %v", err)
	}
	closeBody(resp)

	if listed(searchPage(t, title), title) {
		t.Errorf("task %q is still listed after delete", title)
	}
}

func TestEditTask(t *testing.T) {
	title := fmt.Sprintf("Edit-test-%d", time.Now().UnixNano())
	body := createTask(t, title)
	id := findTaskID(t, body, title)

	newTitle := fmt.Sprintf("edited-%d", time.Now().UnixNano())
	form := url.Values{"id": {id}, "ftitle": {newTitle}, "fdescription": {"edited description"}}
	resp, err := http.PostForm(baseURL+"/edit/", form)
	if err != nil {
		t.Fatalf("edit task: %v", err)
	}
	closeBody(resp)

	if !listed(searchPage(t, newTitle), newTitle) {
		t.Errorf("edited title %q is not listed", newTitle)
	}
	if listed(searchPage(t, title), title) {
		t.Errorf("old title %q is still listed after edit", title)
	}
}

// TestRecommendedSteps checks the whole pipeline: the server publishes a
// "created" event, the worker consumes it and stores steps, the page shows them.
func TestRecommendedSteps(t *testing.T) {
	title := fmt.Sprintf("steps-test-%d", time.Now().UnixNano())
	body := createTask(t, title)
	id := findTaskID(t, body, title)

	// "steps pending" is the placeholder; a bare "steps" class means the worker filled it in.
	done := regexp.MustCompile(regexp.QuoteMeta(id) + `">\s*<button type="submit">Delete</button>\s*</form>\s*<p class="steps">`)

	// Longer than Kafka's default 45s session timeout: if a previous worker died
	// without leaving the group, the new one isn't assigned the partition until then.
	const timeout = 60 * time.Second
	deadline := time.Now().Add(timeout)
	for {
		// Tasks are listed oldest first, so the new one is on the last page;
		// asking for a page past the end redirects there.
		resp, err := http.Get(baseURL + "/?page=1000000")
		if err != nil {
			t.Fatalf("get home page: %v", err)
		}
		page, err := io.ReadAll(resp.Body)
		closeBody(resp)
		if err != nil {
			t.Fatal(err)
		}

		if done.Match(page) {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("no recommended steps for task %s after %s; is the worker running?", id, timeout)
		}
		time.Sleep(500 * time.Millisecond)
	}
}

// closeBody closes resp's body. The body has already been read or isn't
// needed, so a close error can't change the test result.
func closeBody(resp *http.Response) {
	_ = resp.Body.Close()
}
