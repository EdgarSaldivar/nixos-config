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
	"os"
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
	a := &app{ID: "x", Cards: []place{{"a", []string{"big"}}, {"b", []string{"big"}}}}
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
		if st, why := judge(a.Cards[0], world["a"], c.r, nil, c.wants); st != c.want || !strings.Contains(why, c.why) {
			t.Errorf("%+v %v: %v %q", c.r, c.wants, st, why)
		}
	}
	if st, why := judge(a.Cards[1], world["b"], &reading{Mode: "serving", Profile: "big"}, nil, []string{"video"}); st != no || why != "serves Big, which cannot take video" {
		t.Errorf("sent a video to a card without it: %v %q", st, why)
	}
	if st, _ := judge(a.Cards[1], world["b"], nil, nil, nil); st != no {
		t.Error("would wake a machine that cannot be woken")
	}
	// What it did when it last answered is what it wakes up with.
	for _, c := range []struct {
		last  reading
		wants []string
		want  state
	}{
		{reading{Mode: "serving", Profile: "big"}, []string{"video"}, asleep},
		{reading{Mode: "loading", Profile: "big"}, nil, asleep},
		{reading{Mode: "loading"}, nil, asleep},
		{reading{Mode: "serving", Profile: "text"}, nil, no},
		{reading{Mode: "serving", Profile: "big"}, []string{"audio"}, no},
		{reading{Mode: "free"}, nil, no},
		// A game or a job ends with the machine.
		{reading{Mode: "gaming"}, nil, asleep},
		{reading{Mode: "job"}, nil, asleep},
	} {
		if st, why := judge(a.Cards[0], world["a"], nil, &c.last, c.wants); st != c.want {
			t.Errorf("asleep after %+v: %v %q", c.last, st, why)
		}
	}
	// A choice that ran out while it slept: what comes back then is what counts.
	timed := &reading{Mode: "free", Until: 100, Back: "big"}
	for _, c := range []struct {
		r    *reading
		at   int64
		want state
	}{
		{timed, 99, no}, {timed, 100, asleep},
		{&reading{Mode: "serving", Profile: "big", Until: 100, Back: "free"}, 100, no},
		{&reading{Mode: "serving", Profile: "big", Until: 100, Back: "text"}, 100, no},
		{&reading{Mode: "free", Until: 100}, 100, asleep},
		{nil, 100, asleep},
	} {
		if st, why := judge(a.Cards[0], world["a"], nil, c.r.at(c.at), nil); st != c.want {
			t.Errorf("%+v at %d: %v %q", c.r, c.at, st, why)
		}
	}
	// Held to a model that this card never has: not worth waking or waiting for.
	for _, r := range []*reading{nil, {Mode: "free"}, {Mode: "serving", Profile: "big"}} {
		if st, _ := judge(place{Card: "a"}, world["a"], r, nil, nil); st != no {
			t.Errorf("without the model: %+v %v", r, st)
		}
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
		{ID: "home", Title: "Home", Listed: true, Cards: []place{{"a", []string{"big"}}, {"b", []string{"big"}}}},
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
	// It would wake up with a model that is not for this one.
	f.set("a", "")
	began := time.Now()
	if resp, _ := f.post(t, chat, `{"model":"text"}`); resp.StatusCode != 503 || time.Since(began) > 5*time.Second {
		t.Error("waited for a machine that would not help")
	}
	f.wait = 50 * time.Millisecond
	if resp, _ := f.post(t, chat, `{"model":"home"}`); resp.StatusCode != 503 {
		t.Error("waits for ever")
	}
}

// ask is post with the router's memory as it is.
func (f *fleet) ask(t *testing.T, name string) (int, string, string) {
	t.Helper()
	resp, err := http.Post(f.url+chat, "application/json", strings.NewReader(`{"model":"`+name+`"}`))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, resp.Header.Get("X-Gpu-Card"), string(b)
}

func (f *fleet) wokeA() bool {
	f.router.mu.Lock()
	defer f.router.mu.Unlock()
	return !f.woken[world["a"].MAC].IsZero()
}

func (f *fleet) put(t *testing.T, path string) int {
	t.Helper()
	q, _ := http.NewRequest("PUT", f.url+path, nil)
	resp, err := http.DefaultClient.Do(q)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	return resp.StatusCode
}

func TestWakesOnlyForNeed(t *testing.T) {
	f := start(t)
	f.wait = 300 * time.Millisecond
	f.set("a", "serving big")
	f.set("b", "serving big")
	if _, on, _ := f.ask(t, "home"); on != "host a" {
		t.Fatal("this test proves nothing")
	}
	// Put to sleep, and another card has the model: in the very first request too.
	f.set("a", "")
	f.sick["a"] = true
	for range 3 {
		if code, on, body := f.ask(t, "home"); code != 200 || on != "host b" {
			t.Fatalf("%d %s %s", code, on, body)
		}
		time.Sleep(30 * time.Millisecond)
	}
	if f.wokeA() {
		t.Error("woke a machine though another card was ready")
	}
	// The other one is loading it: worth waiting for.
	f.set("b", "loading big")
	f.ask(t, "home")
	if f.wokeA() {
		t.Error("woke a machine though another card was loading")
	}
	f.set("b", "gaming")
	time.Sleep(30 * time.Millisecond)
	f.ask(t, "home")
	if !f.wokeA() {
		t.Error("nobody woke it")
	}
}

func TestWakesForOneThatHangs(t *testing.T) {
	// gpu-seatd says "loading" of a model that hangs, for as long as it does.
	for _, mode := range []string{"serving big", "loading big"} {
		f := start(t)
		f.wait, f.slow = time.Second, 300*time.Millisecond
		f.sick["a"], f.sick["b"] = true, true
		f.set("b", mode)
		f.ask(t, "home")
		if !f.wokeA() {
			t.Errorf("waited for a card that says %q and does not answer", mode)
		}
	}
}

func TestStuckIsNotForgotten(t *testing.T) {
	f := start(t)
	f.set("b", "loading big")
	h, b := f.hosts[f.conf.Cards["b"].Status], f.conf.Cards["b"]
	look := func(mode string) time.Time {
		f.set("b", mode)
		f.forget()
		return f.read(b, "b", false).since
	}
	first := look("loading big")
	for _, mode := range []string{"", "loading big", "loading", "loading big"} {
		look(mode)
	}
	if got := look("loading big"); first.IsZero() || !got.Equal(first) {
		t.Error("a lost answer or a crash started the clock again")
	}
	if got := look("serving big"); !got.After(first) || h.missed != 0 {
		t.Error("a new state has the old clock")
	}
}

func TestWaitsBeforeItWakes(t *testing.T) {
	// The other card changes its model: that is worth a moment.
	f := start(t)
	f.wait, f.pass = 5*time.Second, 2*time.Second
	f.set("b", "other")
	go func() {
		time.Sleep(200 * time.Millisecond)
		f.set("b", "serving big")
	}()
	if code, on, body := f.ask(t, "home"); code != 200 || on != "host b" || f.wokeA() {
		t.Errorf("a switch: %d %s %s, woke it: %v", code, on, body, f.wokeA())
	}
	// One lost answer of a card that is fine. It is asked first, as for SeerrAI.
	f = start(t)
	f.wait, f.pass = 5*time.Second, 2*time.Second
	slices.Reverse(f.apps["home"].Cards)
	f.set("b", "serving big")
	f.ask(t, "home")
	f.set("b", "")
	time.Sleep(30 * time.Millisecond)
	go func() {
		time.Sleep(10 * time.Millisecond)
		f.set("b", "serving big")
	}()
	if code, on, body := f.ask(t, "home"); code != 200 || on != "host b" || f.wokeA() {
		t.Errorf("a lost answer: %d %s %s, woke it: %v", code, on, body, f.wokeA())
	}
	// Empty for long: nothing will come of it, so there is no wait before waking.
	f = start(t)
	f.wait, f.pass = 300*time.Millisecond, 100*time.Millisecond
	f.set("b", "free")
	f.ask(t, "sheets")
	time.Sleep(150 * time.Millisecond)
	began := time.Now()
	f.ask(t, "home")
	f.router.mu.Lock()
	woken := f.woken[world["a"].MAC]
	f.router.mu.Unlock()
	if woken.IsZero() || woken.Sub(began) > 90*time.Millisecond {
		t.Error("waited for a card that has been empty all along")
	}
}

// A request that is on its way to a card when that is reserved goes elsewhere.
func TestReservedMeanwhile(t *testing.T) {
	f := start(t)
	f.wait = 3 * time.Second
	f.set("a", "serving big")
	f.set("b", "serving big")
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if f.put(t, "/reserve/a?on=true") != 200 {
			t.Error("not reserved")
		}
		w.WriteHeader(500)
	}))
	defer slow.Close()
	f.conf.Cards["a"].Lease = slow.URL
	if code, on, body := f.ask(t, "home"); code != 200 || on != "host b" || len(f.sent("a")) != 0 {
		t.Errorf("%d %s %s", code, on, body)
	}
}

func TestByHand(t *testing.T) {
	f := start(t)
	file := t.TempDir() + "/by-hand.json"
	f.load(file)
	f.apps["big"], f.use["big"] = &app{ID: "big", Title: "Big", Cards: f.apps["home"].Cards}, &use{}
	f.set("a", "serving big")
	f.set("b", "serving big")
	expect := func(what, name, card string) {
		t.Helper()
		if code, on, body := f.ask(t, name); on != card || (card == "") != (code == 503) {
			t.Errorf("%s: %s went to %q: %d %s", what, name, on, code, body)
		}
	}
	do := func(path string) {
		t.Helper()
		if code := f.put(t, path); code != 200 {
			t.Fatalf("%s: %d", path, code)
		}
	}
	expect("as listed", "home", "host a")
	do("/reserve/a?on=true")
	expect("reserved", "home", "host b")
	expect("reserved", "big", "host b")
	do("/pin/home?card=a")
	expect("pinned to a reserved card", "home", "host a")
	expect("a pin is one app's", "big", "host b")
	// Strict: nothing goes elsewhere in silence.
	f.set("a", "serving text")
	time.Sleep(30 * time.Millisecond)
	if code, _, body := f.ask(t, "home"); code != 503 || !strings.Contains(body, "Home is set to use one card only: host a serves Text") {
		t.Errorf("pinned: %d %s", code, body)
	}
	// Both are there after a restart, and what does not exist any more is not.
	again := start(t)
	again.load(file)
	if s := again.router.set; s.Pins["home"] != "a" || !slices.Equal(s.Reserved, []string{"a"}) {
		t.Errorf("after a restart: %+v", s)
	}
	os.WriteFile(file, []byte(`{"pins":{"home":"gone","gone":"a","big":"a","sheets":"a"},"reserved":["gone","b"]}`), 0o600)
	again = start(t)
	again.load(file)
	if s := again.router.set; len(s.Pins) != 0 || !slices.Equal(s.Reserved, []string{"b"}) {
		t.Errorf("took up what is not there: %+v", s)
	}
	os.WriteFile(file, []byte(`{"pi`), 0o600)
	again = start(t)
	again.load(file)

	resp, err := http.Get(f.url + "/apps")
	if err != nil {
		t.Fatal(err)
	}
	var got struct {
		Apps     []map[string]any
		Reserved []string
	}
	json.NewDecoder(resp.Body).Decode(&got)
	resp.Body.Close()
	if got.Apps[0]["pin"] != "a" || got.Apps[0]["state"] != "none" || got.Apps[1]["pin"] != nil || !slices.Equal(got.Reserved, []string{"a"}) {
		t.Errorf("the list says %+v", got)
	}
	do("/pin/home?card=")
	do("/reserve/a?on=false")
	f.set("a", "serving big")
	time.Sleep(30 * time.Millisecond)
	expect("as listed again", "home", "host a")

	for _, path := range []string{"/pin/home", "/pin/home?card=c", "/pin/sheets?card=a", "/pin/big?card=a", "/pin/x?card=a", "/reserve/x?on=true", "/reserve/a", "/reserve/a?on=1", "/", "/v1/models"} {
		if code := f.put(t, path); code != 400 {
			t.Errorf("PUT %s: %d", path, code)
		}
	}
	q, _ := http.NewRequest("PUT", f.url+"/reserve/a?on=true", nil)
	q.Header.Set("Origin", "http://evil.example")
	if resp, err := http.DefaultClient.Do(q); err != nil || resp.StatusCode != 403 {
		t.Error("a web page can change it")
	}
	// It cannot be kept, so it does not count either.
	f.file = t.TempDir() + "/no/such/folder"
	if code := f.put(t, "/reserve/a?on=true"); code != 500 || len(f.byHand().Reserved) != 0 {
		t.Errorf("half a change: %d", code)
	}
}

// A card that is reserved while its machine sleeps is not woken for anyone.
func TestReservedSleeps(t *testing.T) {
	f := start(t)
	f.wait = 300 * time.Millisecond
	f.set("b", "gaming")
	f.put(t, "/reserve/a?on=true")
	if code, _, body := f.ask(t, "home"); code != 503 || !strings.Contains(body, "host a is reserved") || f.wokeA() {
		t.Errorf("%d %s", code, body)
	}
}

func TestOneModelOfAnApp(t *testing.T) {
	f := start(t)
	f.apps["home"].Cards[0].Models = []string{"text", "big"}
	f.set("a", "serving text")
	f.set("b", "serving big")
	for name, card := range map[string]string{"home": "host a", "home:big": "host b", "home:text": "host a"} {
		if code, on, body := f.ask(t, name); code != 200 || on != card {
			t.Errorf("%s: %d %s %s", name, code, on, body)
		}
	}
	// The app's pin holds for it too, and the use is the app's.
	f.put(t, "/pin/home?card=a")
	if code, _, _ := f.ask(t, "home:big"); code != 503 {
		t.Error("left the card it is pinned to")
	}
	if f.use["home"].Last == 0 {
		t.Error("not counted")
	}
	for _, name := range []string{"home:", "home:none", "x:big", "sheets:text"} {
		if code, _, _ := f.ask(t, name); code != 404 {
			t.Errorf("%s: %d", name, code)
		}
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
