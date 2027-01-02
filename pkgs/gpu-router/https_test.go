package main

import (
	"fmt"
	"net/http"
	"strings"
	"testing"
)

// What tailscaled passes on from its HTTPS port comes from this machine, and
// says who asked.
func TestOverHTTPS(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	f.set("b", "serving big")
	var got http.Header
	f.do = func(w http.ResponseWriter, q *http.Request) { got = q.Header.Clone(); fmt.Fprint(w, "{}") }
	ask := func(method, path string, from ...string) int {
		t.Helper()
		q, _ := http.NewRequest(method, f.url+path, strings.NewReader(`{"model":"home"}`))
		for _, x := range from {
			q.Header.Add("X-Forwarded-For", x)
		}
		q.Header.Set("Tailscale-User-Login", "someone@example.com")
		q.Header.Set("Tailscale-User-Name", "Someone")
		resp, err := http.DefaultClient.Do(q)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	for _, from := range []string{"100.80.226.32", "fd7a:115c:a1e0::1"} {
		got = nil
		if code := ask("POST", chat, from); code != 200 || got == nil {
			t.Errorf("%s: %d", from, code)
		}
		for h := range got {
			if strings.HasPrefix(h, "Tailscale-") || strings.HasPrefix(h, "X-Forwarded-") {
				t.Errorf("the model server is told %s", h)
			}
		}
	}
	for _, from := range [][]string{{"10.42.0.7"}, {"::ffff:10.42.0.7"}, {"192.168.1.5"}, {"127.0.0.1"}, {""}, {"x"}, {"100.80.226.32, 10.42.0.7"}, {"100.80.226.32", "10.42.0.7"}} {
		got = nil
		if code := ask("POST", chat, from...); code != 403 || got != nil {
			t.Errorf("%q may ask for an answer: %d", from, code)
		}
		if code := ask("PUT", "/reserve/a?on=true", from...); code != 403 || len(f.byHand().Reserved) != 0 {
			t.Errorf("%q may change something: %d", from, code)
		}
		if code := ask("GET", "/usage", from...); code != 403 {
			t.Errorf("%q may read: %d", from, code)
		}
	}
	// An app on this machine asks directly, and says nothing.
	if code := ask("POST", chat); code != 200 {
		t.Errorf("directly: %d", code)
	}
}
