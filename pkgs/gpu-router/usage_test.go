package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

func TestCounted(t *testing.T) {
	for in, want := range map[string][2]int64{
		`{"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3,"total_tokens":15},"x":null}`:           {12, 3},
		`data: {"choices": [], "usage": {"prompt_tokens": 12, "completion_tokens": 3}}` + "\n\ndata: [DONE]\n\n": {12, 3},
		`data: {"usage":{"completion_tokens":1}}` + "\n" + `data: {"usage":{"completion_tokens":2}}`:             {0, 2},
		`{"response":{"usage":{"input_tokens":7,"output_tokens":8}}}`:                                            {7, 8},
		`data: {"usage":{"prompt_tokens":4,"completion_tokens":5}}` + "\n" + `data: {"usage":null}`:              {4, 5},
		`{"content":"\"usage\":{\"prompt_tokens\":99}"}`:                                                         {0, 0},
		`{"usage"`:                        {0, 0},
		`{"usage":{"prompt_tokens":1`:     {0, 0},
		`{"usage":{"prompt_tokens":"x"}}`: {0, 0},
		`{"usage":{"prompt_tokens":-5,"completion_tokens":99999999999}}`: {0, 1 << 24},
		"": {0, 0},
	} {
		if got := counted([]byte(in)); got.Read != want[0] || got.Wrote != want[1] {
			t.Errorf("%s: %+v", in, got)
		}
	}
}

func TestUsage(t *testing.T) {
	f := start(t)
	file := t.TempDir() + "/usage.json"
	f.usage.load(file)
	f.set("a", "serving big")
	f.set("b", "serving big")
	long := strings.Repeat("x", 3*tailSize)
	f.do = func(w http.ResponseWriter, q *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprintf(w, "data: {\"c\":%q}\n\n", long)
		w.(http.Flusher).Flush()
		time.Sleep(200 * time.Millisecond)
		fmt.Fprint(w, `data: {"usage":{"prompt_tokens":100,"completion_tokens":20}}`+"\n\ndata: [DONE]\n\n")
	}
	if _, _, body := f.ask(t, "home"); !strings.Contains(body, long) || !strings.HasSuffix(body, "[DONE]\n\n") {
		t.Error("the answer was changed on its way")
	}
	f.do = func(w http.ResponseWriter, q *http.Request) {
		fmt.Fprint(w, `{"usage":{"prompt_tokens":1,"completion_tokens":1}}`)
	}
	f.ask(t, "home")
	f.ask(t, "sheets")
	f.do = func(w http.ResponseWriter, q *http.Request) { w.WriteHeader(500) }
	f.ask(t, "home")
	f.set("b", "gaming")
	time.Sleep(30 * time.Millisecond)
	f.ask(t, "sheets")
	f.ask(t, "nobody")

	get := func() (got struct {
		Today, Week span
		Days        []bar
	}) {
		resp, err := http.Get(f.url + "/usage")
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
			t.Fatal(err)
		}
		return got
	}
	// An answer is counted when it has gone out, which the one who asked may see first.
	for range 50 {
		if g := get(); len(g.Today.Apps) == 2 && g.Today.Apps[0].Requests == 3 && g.Today.Apps[1].Requests == 2 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	got := get()
	if len(got.Today.Apps) != 2 || len(got.Days) != 7 {
		t.Fatalf("%+v", got)
	}
	home, sheets := got.Today.Apps[0], got.Today.Apps[1]
	if home.ID != "home" || home.Title != "Home" || home.Requests != 3 || home.Failed != 1 || home.Read != 101 || home.Wrote != 21 || home.Card != "a" {
		t.Errorf("%+v", home)
	}
	// 20 tokens in 0.2 s, and only the answer that came word by word.
	if home.Speed < 20 || home.Speed > 100 {
		t.Errorf("speed %d", home.Speed)
	}
	if sheets.Requests != 2 || sheets.Failed != 1 || sheets.Card != "b" || sheets.Speed != 0 {
		t.Errorf("%+v", sheets)
	}
	if got.Days[6].Apps["home"] != 3 || got.Days[5].Apps["home"] != 0 || got.Week.Apps[0].Requests != 3 {
		t.Errorf("%+v", got.Days)
	}

	// A model that dies in the middle of an answer failed, and an app that hangs up
	// in the middle of one did not.
	wait := func(n int64) appUse {
		t.Helper()
		for range 100 {
			for _, a := range get().Today.Apps {
				if a.ID == "home" && a.Requests == n {
					return a
				}
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatalf("%d requests were not counted: %+v", n, get().Today.Apps)
		return appUse{}
	}
	f.do = func(w http.ResponseWriter, q *http.Request) {
		fmt.Fprint(w, "data: {}\n\n")
		w.(http.Flusher).Flush()
		panic(http.ErrAbortHandler)
	}
	if resp, err := http.Post(f.url+chat, "application/json", strings.NewReader(`{"model":"home"}`)); err == nil {
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
	}
	if a := wait(4); a.Failed != 2 {
		t.Errorf("died in the middle: %+v", a)
	}
	f.do = func(w http.ResponseWriter, q *http.Request) {
		fmt.Fprint(w, "data: {}\n\n")
		w.(http.Flusher).Flush()
		<-q.Context().Done()
	}
	ctx, leave := context.WithCancel(t.Context())
	q, _ := http.NewRequestWithContext(ctx, "POST", f.url+chat, strings.NewReader(`{"model":"home"}`))
	resp, err := http.DefaultClient.Do(q)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Read(make([]byte, 4))
	leave()
	resp.Body.Close()
	if a := wait(5); a.Failed != 2 {
		t.Errorf("an app that hung up: %+v", a)
	}

	// It is there after a restart, and goes on.
	f.usage.save()
	u := newUsage()
	u.load(file)
	u.request("home", "b", tally{Wrote: 4})
	r := u.report(nil)["today"].(span)
	if r.Apps[0].Requests != 6 || r.Apps[0].Wrote != 25 || r.Apps[0].Title != "home" {
		t.Errorf("after a restart: %+v", r.Apps[0])
	}
	for _, broken := range []string{`{`, `[null,{"day":"x"},{"day":"y","apps":{"a":null,"b":{}},"cards":{"c":null}}]`} {
		os.WriteFile(file, []byte(broken), 0o600)
		u := newUsage()
		u.load(file)
		u.request("b", "c", tally{})
		u.sample("c", nil, time.Second)
		u.report(nil)
	}
}

func TestHours(t *testing.T) {
	u := newUsage()
	at := time.Date(2027, 1, 1, 12, 0, 0, 0, time.Local)
	u.now = func() time.Time { return at }
	idle := &reading{Mode: "serving", Watts: 33, LimitW: 250}
	busy := &reading{Mode: "serving", Watts: 240, LimitW: 250}
	for _, s := range []*reading{idle, busy, busy, {Mode: "gaming", Watts: 200, LimitW: 320}, {Mode: "free"}, nil} {
		u.sample("n-4090", s, 15*time.Second)
	}
	// Names from the network stay names.
	u.sample("x | bash=/evil", idle, time.Second)
	u.sample("n-4090", &reading{Mode: "x | bash=/evil"}, time.Second)
	c := u.report(nil)["today"].(span).Cards
	if len(c) != 1 || c[0].Working != 45 || fmt.Sprint(c[0].Modes) != "map[free:15 gaming:15 off:15 serving:45]" {
		t.Errorf("%+v", c)
	}
	// Reading it does not change it.
	if again := u.report(nil)["today"].(span).Cards; again[0].Working != 45 {
		t.Error("the hours at work are gone after one look")
	}
	// Yesterday is in the week, last week is not, and a month is kept.
	at = at.AddDate(0, 0, 1)
	u.sample("n-4090", busy, 15*time.Second)
	r := u.report(nil)
	if r["today"].(span).Cards[0].Working != 15 || r["week"].(span).Cards[0].Working != 60 {
		t.Errorf("%+v", r)
	}
	if b := r["days"].([]bar); b[5].Cards["n-4090"] != 45 || b[6].Cards["n-4090"] != 15 || b[6].Day != "2027-01-02" {
		t.Errorf("%+v", b)
	}
	// The clock is set back over midnight and forth again: the day is there twice.
	at = at.AddDate(0, 0, -1)
	u.sample("n-4090", busy, 15*time.Second)
	at = at.AddDate(0, 0, 1)
	u.sample("n-4090", busy, 15*time.Second)
	if b := u.report(nil)["days"].([]bar); b[5].Cards["n-4090"] != 60 || b[6].Cards["n-4090"] != 30 {
		t.Errorf("after the clock went back: %+v", b)
	}
	at = at.AddDate(0, 0, 7)
	if w := u.report(nil)["week"].(span); len(w.Cards) != 0 {
		t.Errorf("last week still counts: %+v", w)
	}
	for range 40 {
		at = at.AddDate(0, 0, 1)
		u.sample("n-4090", busy, time.Second)
	}
	if len(u.days) != keepDays {
		t.Errorf("keeps %d days", len(u.days))
	}
}
