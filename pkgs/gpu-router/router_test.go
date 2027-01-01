package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestScan(t *testing.T) {
	for _, c := range []struct {
		in, model, wants string
		bad              bool
	}{
		{in: `{"model":"home","messages":[]}`, model: "home"},
		{in: ` { "stream" : true , "model" : "a\"b" } `, model: `a"b`},
		{in: `{"messages":[{"role":"user","content":"say \"model\": \"x\" {[\\"}]}`},
		{in: `{"tools":[ ],"model":"m"}`, model: "m"},
		{in: `{"tools":[{"type":"function","function":{"name":"image"}}],"model":"m"}`, model: "m", wants: "tools"},
		// A tool that talks about images sends none.
		{in: `{"model":"m","tools":[{"parameters":{"properties":{"type":"image_url"}}}]}`, model: "m", wants: "tools"},
		{in: `{"model":"m","messages":[{"content":[{"type":"text","text":"video_url"},{"type":"image_url","image_url":{"url":"data:,"}}]}]}`, model: "m", wants: "images"},
		{in: `{"model":"m","messages":[{"content":[{"type":"video_url"},{"type":"image_url"},{"type":"image_url"}]}]}`, model: "m", wants: "video images"},
		{in: `{"model":"m","messages":[{"content":[{"image_url":{"url":"x"}}]}],"functions":[{}]}`, model: "m", wants: "images tools"},
		{in: `{"model":"m","input":[{"content":[{"type":"input_image"}]}]}`, model: "m", wants: "images"},
		// The name inside a message is not the request's.
		{in: `{"messages":[{"model":"x"}],"model":"m"}`, model: "m"},
		{in: `{}`},
		{in: `{"model":"a","model":"b"}`, bad: true},
		{in: `{"model":7}`, bad: true},
		{in: `{"model":{"model":"x"}}`, bad: true},
		{in: `[{"model":"a"}]`, bad: true},
		{in: `{"model":"a"`, bad: true},
		{in: `"{"`, bad: true},
		{in: ``, bad: true},
	} {
		s, err := scan([]byte(c.in))
		if (err != nil) != c.bad {
			t.Errorf("%s: %v", c.in, err)
		} else if err == nil && (s.model != c.model || strings.Join(s.wants, " ") != c.wants) {
			t.Errorf("%s: got %q %v", c.in, s.model, s.wants)
		}
	}
}

func FuzzScan(f *testing.F) {
	f.Add([]byte(`{"model":"m","messages":[{"content":[{"type":"image_url"}]}],"tools":[{}]}`))
	f.Fuzz(func(t *testing.T, b []byte) {
		s, err := scan(b)
		if err != nil {
			return
		}
		var want map[string]any
		if json.Unmarshal(b, &want) != nil {
			t.Fatal("took what is not an object")
		}
		if m, _ := want["model"].(string); s.end != 0 && m != s.model {
			t.Fatalf("%q is not %q", s.model, m)
		}
	})
}

var world = map[string]*card{
	"a": {Name: "host a", MAC: "00:00:00:00:00:01", Models: map[string]model{
		"big":  {Label: "Big", Can: []string{"images", "video", "tools"}, Context: 200},
		"text": {Label: "Text", Can: []string{"tools"}, Context: 100}}},
	"b": {Name: "host b", Models: map[string]model{"big": {Label: "Big", Can: []string{"images", "tools"}, Context: 150}}},
}

func TestJudge(t *testing.T) {
	a := &app{ID: "x", Wake: true, Cards: []place{{"a", []string{"big"}}, {"b", []string{"big"}}}}
	for _, c := range []struct {
		r     *reading
		wants []string
		want  state
		why   string
	}{
		{&reading{Mode: "serving", Profile: "big"}, nil, ready, ""},
		{&reading{Mode: "serving", Profile: "big"}, []string{"video"}, ready, ""},
		{&reading{Mode: "loading", Profile: "big"}, nil, soon, "loading"},
		// It may be any good, and it is still not for this app.
		{&reading{Mode: "serving", Profile: "text"}, nil, no, "serves Text, which is not for this"},
		{&reading{Mode: "serving", Profile: "new"}, nil, no, "serves another model"},
		{&reading{Mode: "gaming", Profile: "big"}, nil, no, "game"},
		{&reading{Mode: "training"}, nil, no, "training"},
		{&reading{Mode: "trying", Profile: "big"}, nil, no, "training"},
		{&reading{Mode: "job"}, nil, no, "job"},
		{&reading{Mode: "other"}, nil, maybe, "another program"},
		{&reading{Mode: "free"}, nil, maybe, "no model"},
		{&reading{Mode: "loading"}, nil, soon, "loading"},
		{&reading{Mode: "failed", Profile: "big"}, nil, no, "error"},
		{&reading{Mode: "unknown"}, nil, no, "does not say"},
		{&reading{}, nil, no, "does not say"},
		{nil, nil, asleep, "does not answer"},
	} {
		if st, why := judge(a, a.Cards[0], world["a"], c.r, c.wants); st != c.want || !strings.Contains(why, c.why) {
			t.Errorf("%+v %v: %v %q", c.r, c.wants, st, why)
		}
	}
	if st, why := judge(a, a.Cards[1], world["b"], &reading{Mode: "serving", Profile: "big"}, []string{"video"}); st != no || why != "serves Big, which cannot take video" {
		t.Errorf("sent a video to a card without it: %v %q", st, why)
	}
	if st, _ := judge(a, a.Cards[1], world["b"], nil, nil); st != no {
		t.Error("would wake a machine that cannot be woken")
	}
	if st, _ := judge(&app{}, a.Cards[0], world["a"], nil, nil); st != no {
		t.Error("wakes a machine for an app that may not")
	}
	if !possible(a, world, []string{"video"}) || possible(a, world, []string{"audio"}) {
		t.Error("possible")
	}
	if n, can := common(a, world); n != 150 || !slices.Equal(can, []string{"images", "tools"}) {
		t.Errorf("promises %d %v", n, can)
	}
}

// fleet is a set of fake machines, one card each.
type fleet struct {
	*router
	url  string
	mu   sync.Mutex
	mode map[string]string // card -> "serving big", or "" for no answer
	sick map[string]bool
	got  map[string][]string // card -> the bodies its model server received
	do   func(w http.ResponseWriter, q *http.Request)
	// What the lease service answers, and the calls it had.
	lease  int
	leases []string
}

func (f *fleet) set(card, mode string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.mode[card] = mode
}

func (f *fleet) sent(card string) []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.got[card])
}

func start(t *testing.T) *fleet {
	f := &fleet{mode: map[string]string{}, sick: map[string]bool{}, got: map[string][]string{}, lease: 201}
	c := config{Cards: map[string]*card{}, Wait: 1}
	for id, w := range world {
		mux := http.NewServeMux()
		mux.HandleFunc("GET /seats", func(w http.ResponseWriter, _ *http.Request) {
			f.mu.Lock()
			defer f.mu.Unlock()
			mode, profile, _ := strings.Cut(f.mode[id], " ")
			if mode == "" {
				w.WriteHeader(500)
				return
			}
			fmt.Fprintf(w, `{"seats":[null,{"id":%q,"mode":%q,"profile":%q}]}`, id, mode, profile)
		})
		mux.HandleFunc("GET /health", func(w http.ResponseWriter, _ *http.Request) {
			f.mu.Lock()
			defer f.mu.Unlock()
			if f.sick[id] {
				w.WriteHeader(503)
			}
		})
		mux.HandleFunc("/lease", func(w http.ResponseWriter, q *http.Request) {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.leases = append(f.leases, q.Method)
			w.WriteHeader(f.lease)
			fmt.Fprint(w, `{"id":"7"}`)
		})
		mux.HandleFunc("/lease/7", func(w http.ResponseWriter, q *http.Request) {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.leases = append(f.leases, q.Method)
		})
		mux.HandleFunc("/", func(w http.ResponseWriter, q *http.Request) {
			b, _ := io.ReadAll(q.Body)
			for _, h := range []string{"Authorization", "Cookie", "Idempotency-Key"} {
				if q.Header.Get(h) != "" {
					t.Errorf("%s went on to the card", h)
				}
			}
			f.mu.Lock()
			f.got[id] = append(f.got[id], string(b))
			do := f.do
			f.mu.Unlock()
			if do != nil {
				do(w, q)
				return
			}
			fmt.Fprint(w, `{"ok":true}`)
		})
		s := httptest.NewServer(mux)
		t.Cleanup(s.Close)
		n := *w
		n.Status, n.URL, n.Broadcast = s.URL+"/seats", s.URL, "127.0.0.1:9"
		n.Models = map[string]model{}
		for k, m := range w.Models {
			m.Served = k + "-on-" + id
			n.Models[k] = m
		}
		if id == "a" {
			n.Lease = s.URL
		}
		c.Cards[id] = &n
	}
	c.Apps = []*app{
		{ID: "home", Title: "Home", Listed: true, Wake: true, Cards: []place{{"a", []string{"big"}}, {"b", []string{"big"}}}},
		{ID: "sheets", Title: "Sheets", Listed: true, Cards: []place{{"b", []string{"big"}}}},
		{ID: "text", Title: "Text", Cards: []place{{"a", []string{"text"}}}},
	}
	r, err := newRouter(c)
	if err != nil {
		t.Fatal(err)
	}
	r.poll, r.pass, r.fresh = 20*time.Millisecond, 50*time.Millisecond, 20*time.Millisecond
	f.router = r
	s := httptest.NewServer(r.handler(""))
	t.Cleanup(s.Close)
	f.url = s.URL
	return f
}

// forget drops what was read a moment ago.
func (f *fleet) forget() {
	for _, h := range f.hosts {
		h.Lock()
		h.at = time.Time{}
		h.Unlock()
	}
}

func (f *fleet) post(t *testing.T, path, body string) (*http.Response, string) {
	t.Helper()
	f.forget()
	q, _ := http.NewRequest("POST", f.url+path, strings.NewReader(body))
	q.Header.Set("Authorization", "Bearer x")
	q.Header.Set("Idempotency-Key", "1")
	resp, err := http.DefaultClient.Do(q)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp, string(b)
}

const chat = "/v1/chat/completions"

func TestRoutes(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	f.set("b", "serving big")

	// By model name, and by path with any name or none: the card's own goes on.
	f.post(t, chat, `{"model":"home","x":1}`)
	f.post(t, "/home"+chat, `{"model":"default"}`)
	f.post(t, "/home"+chat, `{"x":[1]}`)
	f.post(t, "/home"+chat, `{}`)
	want := []string{`{"model":"big-on-a","x":1}`, `{"model":"big-on-a"}`, `{"model":"big-on-a","x":[1]}`, `{"model":"big-on-a"}`}
	if got := f.sent("a"); !slices.Equal(got, want) {
		t.Fatalf("got %q", got)
	}

	// A game on the first card: the next one takes over, and gives it back.
	f.set("a", "gaming")
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.Header.Get("X-Gpu-Card") != "host b" || len(f.sent("b")) != 1 {
		t.Fatal("did not move to the second card")
	}
	f.set("a", "serving big")
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.Header.Get("X-Gpu-Card") != "host a" {
		t.Fatal("did not go back")
	}
	// Loading there, ready here: no waiting.
	f.sick["a"] = true
	f.set("a", "loading big")
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.Header.Get("X-Gpu-Card") != "host b" {
		t.Fatal("waited for a card while another was ready")
	}
	f.sick["a"] = false

	// Video is beyond b's model, so nothing takes it while a has a game on.
	f.set("a", "gaming")
	before := len(f.sent("b"))
	resp, body := f.post(t, chat, `{"model":"home","messages":[{"content":[{"type":"video_url"}]}]}`)
	if resp.StatusCode != 503 || !strings.Contains(body, "host a has a game on; host b serves Big, which cannot take video") || len(f.sent("b")) != before {
		t.Fatalf("%d %s", resp.StatusCode, body)
	}
	if resp, body = f.post(t, chat, `{"model":"sheets","messages":[{"content":[{"type":"video_url"}]}]}`); resp.StatusCode != 400 {
		t.Fatalf("waits for the impossible: %d %s", resp.StatusCode, body)
	}
	// Another model is never used in its place.
	f.set("b", "serving other")
	if resp, body = f.post(t, chat, `{"model":"sheets"}`); resp.StatusCode != 503 || resp.Header.Get("X-Should-Retry") != "true" || !strings.Contains(body, "not for this") {
		t.Fatalf("%d %s", resp.StatusCode, body)
	}
	for body, code := range map[string]int{`{"model":"nope"}`: 404, `{}`: 404, `{`: 400} {
		if resp, _ := f.post(t, chat, body); resp.StatusCode != code {
			t.Errorf("%s: %d", body, resp.StatusCode)
		}
	}
	for _, p := range []string{"/v1/load_lora_adapter", "/sleep", "/home/sleep", "/v1/chat/completions/../../sleep"} {
		if resp, _ := f.post(t, p, `{"model":"home"}`); resp.StatusCode != 404 {
			t.Errorf("%s: %d", p, resp.StatusCode)
		}
	}
}

func TestWaits(t *testing.T) {
	f := start(t)
	f.wait = 20 * time.Second
	f.set("b", "free")
	// Nobody answers at a: it is woken, looks empty, loads, answers late, and gets
	// it once.
	f.sick["a"] = true
	go func() {
		for _, mode := range []string{"free", "loading", "loading big"} {
			time.Sleep(200 * time.Millisecond)
			f.set("a", mode)
		}
		time.Sleep(200 * time.Millisecond)
		f.set("a", "serving big")
		time.Sleep(200 * time.Millisecond)
		f.mu.Lock()
		f.sick["a"] = false
		f.mu.Unlock()
	}()
	if resp, body := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 200 || len(f.sent("a")) != 1 {
		t.Fatalf("%d %s", resp.StatusCode, body)
	}
	if f.woken[world["a"].MAC].IsZero() {
		t.Error("nobody woke it")
	}
	// An app that may not wake is told at once.
	f.set("a", "")
	began := time.Now()
	if resp, _ := f.post(t, chat, `{"model":"text"}`); resp.StatusCode != 503 || time.Since(began) > 5*time.Second {
		t.Error("waited for a machine it may not wake")
	}
	f.wait = 50 * time.Millisecond
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 503 {
		t.Error("waits for ever")
	}
}

func TestLease(t *testing.T) {
	f := start(t)
	f.wait = 60 * time.Millisecond
	f.set("a", "serving big")
	f.post(t, chat, `{"model":"home"}`)
	time.Sleep(50 * time.Millisecond)
	f.mu.Lock()
	if !slices.Equal(f.leases, []string{"POST", "DELETE"}) {
		t.Errorf("leases: %v", f.leases)
	}
	// Going to sleep: nothing may be sent there.
	f.lease = 409
	f.mu.Unlock()
	if resp, body := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 503 || len(f.sent("a")) != 1 {
		t.Errorf("%d %s", resp.StatusCode, body)
	}
	// A broken lease service costs nothing but the lease.
	f.mu.Lock()
	f.lease = 500
	f.mu.Unlock()
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 200 {
		t.Error("needs the lease service")
	}
}

func TestLeaseOfOneWhoLeft(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	var mu sync.Mutex
	var calls []string
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if q.Method == "POST" {
			time.Sleep(300 * time.Millisecond)
			w.WriteHeader(201)
			fmt.Fprint(w, `{"id":"7"}`)
		}
		mu.Lock()
		calls = append(calls, q.Method)
		mu.Unlock()
	}))
	defer slow.Close()
	f.conf.Cards["a"].Lease = slow.URL
	ctx, leave := context.WithTimeout(t.Context(), 150*time.Millisecond)
	defer leave()
	q, _ := http.NewRequestWithContext(ctx, "POST", f.url+chat, strings.NewReader(`{"model":"home"}`))
	if _, err := http.DefaultClient.Do(q); err == nil {
		t.Fatal("this test proves nothing")
	}
	for range 100 {
		time.Sleep(50 * time.Millisecond)
		mu.Lock()
		done := slices.Equal(calls, []string{"POST", "DELETE"})
		mu.Unlock()
		if done {
			if len(f.sent("a")) != 0 {
				t.Error("sent for nobody")
			}
			return
		}
	}
	t.Errorf("the lease was not given back: %v", calls)
}

func TestNeverTwice(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	f.set("b", "serving big")
	// It took the request and died.
	f.do = func(w http.ResponseWriter, _ *http.Request) {
		c, _, _ := w.(http.Hijacker).Hijack()
		c.(*net.TCPConn).SetLinger(0)
		c.Close()
	}
	resp, body := f.post(t, chat, `{"model":"home"}`)
	if resp.StatusCode != 424 || resp.Header.Get("X-Should-Retry") != "false" || len(f.sent("a")) != 1 || len(f.sent("b")) != 0 {
		t.Fatalf("%d %s, a %d, b %d", resp.StatusCode, body, len(f.sent("a")), len(f.sent("b")))
	}
	// Its own error, with its own text.
	f.do = func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(500); fmt.Fprint(w, "out of memory") }
	if resp, body = f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 500 || body != "out of memory" || resp.Header.Get("X-Should-Retry") != "false" || len(f.sent("b")) != 0 {
		t.Fatalf("%d %s", resp.StatusCode, body)
	}
}

func TestStopsInThisVeryMoment(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	f.set("b", "serving big")
	// Healthy, and gone before the request: its lease is the last thing it gives.
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	gone := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if q.URL.Path == "/health" {
			w.Header().Set("Connection", "close")
			l.Close()
		}
	})}
	go gone.Serve(l)
	defer gone.Close()
	f.conf.Cards["a"].URL = "http://" + l.Addr().String()
	resp, body := f.post(t, chat, `{"model":"home"}`)
	if resp.StatusCode != 200 || resp.Header.Get("X-Gpu-Card") != "host b" || len(f.sent("b")) != 1 {
		t.Fatalf("%d %s", resp.StatusCode, body)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.leases) == 0 {
		t.Error("this test proves nothing")
	}
}

func TestStream(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	next, done := make(chan bool), make(chan bool)
	f.do = func(w http.ResponseWriter, q *http.Request) {
		fmt.Fprint(w, "data: one\n\n")
		w.(http.Flusher).Flush()
		<-next
		<-q.Context().Done() // the app hangs up, and the card hears of it
		close(done)
	}
	resp, err := http.Post(f.url+chat, "application/json", strings.NewReader(`{"model":"home"}`))
	if err != nil {
		t.Fatal(err)
	}
	b := make([]byte, 11)
	if _, err := io.ReadFull(resp.Body, b); err != nil || string(b) != "data: one\n\n" {
		t.Fatalf("%q %v", b, err)
	}
	if n := f.now(); n[0]["use"].(use).Active != 1 || n[0]["card"] != "a" {
		t.Errorf("%v", n)
	}
	next <- true
	resp.Body.Close()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("the card goes on writing for nobody")
	}

	// Cut off in the middle: the app must not take half an answer for a whole one.
	f.do = func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, "half")
		w.(http.Flusher).Flush()
		panic(http.ErrAbortHandler)
	}
	if resp, err = http.Post(f.url+chat, "application/json", strings.NewReader(`{"model":"home"}`)); err == nil {
		_, err = io.ReadAll(resp.Body)
	}
	if err == nil {
		t.Error("half an answer looked complete")
	}
}

func TestLimits(t *testing.T) {
	f := start(t)
	f.set("a", "serving big")
	big := append([]byte(`{"model":"home","x":"`), append(bytes.Repeat([]byte("a"), 3<<20), `"}`...)...)
	// Without a length, as some clients send it.
	resp, err := http.Post(f.url+chat, "application/json", io.MultiReader(bytes.NewReader(big)))
	if err != nil || resp.StatusCode != 200 || len(f.sent("a")[0]) != len(big)+4 {
		t.Fatalf("%v %v", resp, err)
	}
	q := httptest.NewRequest("POST", chat, strings.NewReader("{}"))
	q.ContentLength = maxBody + 1
	w := httptest.NewRecorder()
	f.handler("").ServeHTTP(w, q)
	if w.Code != 413 {
		t.Errorf("takes anything: %d", w.Code)
	}
	f.held.Store(maxHeld)
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 503 {
		t.Errorf("fills the memory: %d", resp.StatusCode)
	}
	if f.held.Load() != maxHeld {
		t.Errorf("counts wrong: %d", f.held.Load()-maxHeld)
	}
}

func TestLists(t *testing.T) {
	f := start(t)
	f.set("a", "gaming")
	f.set("b", "free")
	read := func(path string) (v struct {
		Data []struct {
			ID  string
			Max int      `json:"max_model_len"`
			In  []string `json:"input_modalities"`
		}
		Apps []struct{ ID, State, Card, Why string }
	}) {
		f.forget()
		resp, err := http.Get(f.url + path)
		if err != nil || resp.StatusCode != 200 {
			t.Fatalf("%s: %v %v", path, resp, err)
		}
		json.NewDecoder(resp.Body).Decode(&v)
		return
	}
	// Answered without any card: Home Assistant asks for it when it starts.
	if v := read("/v1/models"); len(v.Data) != 3 {
		t.Errorf("%+v", v)
	}
	if v := read("/home/v1/models"); len(v.Data) != 1 || v.Data[0].ID != "home" || v.Data[0].Max != 150 || !slices.Equal(v.Data[0].In, []string{"text", "image"}) {
		t.Errorf("%+v", v)
	}
	if v := read("/apps"); len(v.Apps) != 2 || v.Apps[0].State != "none" || v.Apps[0].Why != "host a has a game on; host b has no model loaded" {
		t.Errorf("%+v", v)
	}
	f.set("b", "serving big")
	if v := read("/apps"); v.Apps[0].State != "ready" || v.Apps[0].Card != "b" {
		t.Errorf("%+v", v)
	}
	// Its own listener is the app, whatever the path says.
	w := httptest.NewRecorder()
	f.handler("sheets").ServeHTTP(w, httptest.NewRequest("GET", "/v1/models", nil))
	if !strings.Contains(w.Body.String(), `"sheets"`) || strings.Contains(w.Body.String(), `"home"`) {
		t.Error(w.Body)
	}
}

func TestSwitching(t *testing.T) {
	f := start(t)
	f.wait, f.pass = 30*time.Second, 5*time.Second
	f.set("a", "serving text")
	f.set("b", "gaming")
	// Between two models a card looks empty for a while.
	f.set("a", "other")
	go func() {
		time.Sleep(200 * time.Millisecond)
		f.set("a", "serving big")
	}()
	if resp, body := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 200 {
		t.Fatalf("%d %s", resp.StatusCode, body)
	}
	// Its status is behind, and its server answers: that is enough.
	f.set("a", "loading big")
	began := time.Now()
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 200 || time.Since(began) > 3*time.Second {
		t.Error("waits for the status to catch up")
	}
	// Switched again in the middle of a long wait: empty for a moment, or silent.
	f.pass = 400 * time.Millisecond
	f.sick["a"] = true
	go func() {
		time.Sleep(600 * time.Millisecond)
		f.set("a", "free")
		time.Sleep(100 * time.Millisecond)
		f.set("a", "serving big")
		f.mu.Lock()
		f.sick["a"] = false
		f.mu.Unlock()
	}()
	if resp, body := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 200 {
		t.Errorf("gave up in the middle of a switch: %s", body)
	}
	// A card left empty is not waited for like one that loads, and a game not at all.
	f.set("a", "free")
	f.pass, began = 200*time.Millisecond, time.Now()
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 503 || time.Since(began) < f.pass || time.Since(began) > 10*time.Second {
		t.Error("waits too long for an empty card")
	}
	f.set("a", "gaming")
	began = time.Now()
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 503 || time.Since(began) > 3*time.Second {
		t.Error("waits for a game to end")
	}
}

func TestDeadMachine(t *testing.T) {
	f := start(t)
	f.set("b", "serving big")
	// It takes the connection and says nothing, like one that was unplugged.
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	dead := "http://" + l.Addr().String() + "/seats"
	f.hosts[dead], f.conf.Cards["a"].Status = &host{}, dead
	for i := range 3 {
		began := time.Now()
		// Older than a moment, but not forgotten.
		for _, h := range f.hosts {
			h.Lock()
			if !h.at.IsZero() {
				h.at = began.Add(-time.Minute)
			}
			h.Unlock()
		}
		resp, err := http.Post(f.url+chat, "application/json", strings.NewReader(`{"model":"home"}`))
		if err != nil || resp.Header.Get("X-Gpu-Card") != "host b" {
			t.Fatalf("%v %v", resp, err)
		}
		if took := time.Since(began); i > 0 && took > 1500*time.Millisecond {
			t.Errorf("request %d paid %s for the dead machine", i+1, took)
		}
	}
}
