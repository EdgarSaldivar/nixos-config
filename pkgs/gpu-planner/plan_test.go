package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"
	"time"
)

var needs = []need{
	{ID: "coding", Title: "Coding", MetBy: []string{"muse", "qwen-fast"}, Cards: []place{{"n", "muse"}, {"e", "muse"}, {"d", "muse"}}},
	{ID: "sheets", Title: "Sheets", MetBy: []string{"small"}, Cards: []place{{"a", "small"}, {"d", "small"}}},
	{ID: "video", Title: "Video", MetBy: []string{"qwen-video", "muse"}, Cards: []place{{"e", "qwen-video"}, {"n", "qwen-video"}}},
}

func cards(over map[string]*seat) map[string]*seat {
	c := map[string]*seat{
		"n": {Mode: "serving", Profile: "muse"},
		"e": {Mode: "serving", Profile: "qwen-video"},
		"a": {Mode: "serving", Profile: "small"},
		"d": {Mode: "free"},
	}
	for k, v := range over {
		if v == nil {
			delete(c, k)
		} else {
			c[k] = v
		}
	}
	return c
}

func TestPlan(t *testing.T) {
	coding := func(s suggestion) suggestion {
		s.Need, s.Title, s.Home = "coding", "Coding", "n"
		return s
	}
	for name, c := range map[string]struct {
		over map[string]*seat
		want []suggestion
	}{
		"all well": {nil, nil},
		// Whatever a person chose is not a cause.
		"nardol set to video":   {map[string]*seat{"n": {Mode: "serving", Profile: "qwen-video"}}, nil},
		"nardol left free":      {map[string]*seat{"n": {Mode: "free"}}, nil},
		"nardol loads a model":  {map[string]*seat{"n": {Mode: "loading", Profile: "muse"}}, nil},
		"a game, and d is free": {map[string]*seat{"n": game}, []suggestion{coding(suggestion{Cause: "gaming", Seat: "d", Model: "muse"})}},
		// Then video goes, which matters less. It is not said again for video:
		// a card that serves is somebody's choice, and Muse reads video too.
		"a game, and d works": {map[string]*seat{"n": game, "d": {Mode: "job"}},
			[]suggestion{coding(suggestion{Cause: "gaming", Seat: "e", Model: "muse", Stops: "qwen-video"})}},
		"a game, coding already on e": {map[string]*seat{"n": game, "e": {Mode: "serving", Profile: "muse"}},
			[]suggestion{coding(suggestion{Cause: "gaming", Seat: "e", Model: "muse", Already: true})}},
		"d is promised to a run": {map[string]*seat{"n": game, "d": {Mode: "free", Paused: "boards"}},
			[]suggestion{coding(suggestion{Cause: "gaming", Seat: "e", Model: "muse", Stops: "qwen-video"})}},
		"nothing can take it": {map[string]*seat{"n": {Mode: "training"}, "e": {Mode: "loading", Profile: "qwen-video"}, "d": {Mode: "training"}},
			[]suggestion{coding(suggestion{Cause: "training"})}},
		"nardol is off":  {map[string]*seat{"n": nil}, []suggestion{coding(suggestion{Cause: "away", Seat: "d", Model: "muse"})}},
		"a mode unheard": {map[string]*seat{"n": {Mode: "dancing"}}, nil},
		// The first need takes d, so sheets has nowhere to go.
		"two at once": {map[string]*seat{"n": game, "a": {Mode: "failed"}}, []suggestion{
			coding(suggestion{Cause: "gaming", Seat: "d", Model: "muse"}), {Need: "sheets", Title: "Sheets", Home: "a", Cause: "failed"}}},
		// Sheets may not take the only coding card.
		"sheets does not push coding out": {map[string]*seat{"n": {Mode: "free"}, "a": {Mode: "job"}, "d": {Mode: "serving", Profile: "muse"}},
			[]suggestion{{Need: "sheets", Title: "Sheets", Home: "a", Cause: "job"}}},
		"sheets may when coding has another": {map[string]*seat{"a": {Mode: "job"}, "d": {Mode: "serving", Profile: "muse"}},
			[]suggestion{{Need: "sheets", Title: "Sheets", Home: "a", Cause: "job", Seat: "d", Model: "small", Stops: "muse"}}},
	} {
		if got := plan(needs, cards(c.over)); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s:\n got %+v\nwant %+v", name, got, c.want)
		}
	}
}

// Whatever the cards do, a suggestion never touches one that is in use by a
// game, a run or a job, and never names a model that card does not list.
func TestPlanNeverTakesABusyCard(t *testing.T) {
	modes := []*seat{nil, {Mode: "serving", Profile: "muse"}, {Mode: "serving", Profile: "qwen-video"}, {Mode: "serving", Profile: "small"}, {Mode: "loading", Profile: "muse"},
		{Mode: "free"}, {Mode: "gaming"}, {Mode: "training"}, {Mode: "trying"}, {Mode: "job"}, {Mode: "other"}, {Mode: "failed"}, {Mode: "unknown"}}
	for _, n := range modes {
		for _, e := range modes {
			for _, a := range modes {
				for _, d := range modes {
					read := cards(map[string]*seat{"n": n, "e": e, "a": a, "d": d})
					used := map[string]bool{}
					for _, s := range plan(needs, read) {
						if s.Seat == "" || s.Already {
							continue
						}
						if m := read[s.Seat]; m == nil || (m.Mode != "free" && m.Mode != "serving") || used[s.Seat] {
							t.Fatalf("%v %v %v %v: takes %s", n, e, a, d, s.Seat)
						}
						used[s.Seat] = true
						listed := false
						for _, need := range needs {
							for _, p := range need.Cards {
								listed = listed || (need.ID == s.Need && p.Seat == s.Seat && p.Model == s.Model)
							}
						}
						if !listed {
							t.Fatalf("%+v is not on the list", s)
						}
					}
				}
			}
		}
	}
}

// watch runs a planner round by round. Each step gives the cards that differ
// from `cards` and how long that lasts, a round every 30 s like the real one.
type watch struct {
	*planner
	t     time.Time
	saves int
}

func newWatch() *watch {
	w := &watch{planner: newPlanner(needs), t: time.Unix(100000, 0)}
	w.save = func([]entry) { w.saves++ }
	return w
}

func (w *watch) see(over map[string]*seat, d time.Duration) {
	for end := w.t.Add(d); w.t.Before(end); w.t = w.t.Add(30 * time.Second) {
		w.round(cards(over), w.t)
	}
}

func (w *watch) lines() (out []suggestion) { return w.answer()["now"].([]suggestion) }

var (
	game    = &seat{Mode: "gaming"}
	museOnD = &seat{Mode: "serving", Profile: "muse"}
	toD     = suggestion{Need: "coding", Title: "Coding", Home: "n", Cause: "gaming", Seat: "d", Model: "muse"}
)

func TestACauseHasToLast(t *testing.T) {
	w := newWatch()
	w.see(map[string]*seat{"n": game}, 2*time.Minute)
	if len(w.log) != 0 || len(w.lines()) != 0 {
		t.Fatal("suggested at once")
	}
	w.see(nil, time.Minute)
	w.see(map[string]*seat{"n": game}, 2*time.Minute)
	if len(w.log) != 0 {
		t.Fatal("counted the time before it went away")
	}
	w.see(map[string]*seat{"n": game}, time.Minute)
	if got := w.lines(); len(got) != 1 || got[0] != toD {
		t.Fatalf("%+v", got)
	}
}

// One game is one entry, whatever is lost or changes meanwhile.
func TestOneEntryPerCause(t *testing.T) {
	w := newWatch()
	w.see(map[string]*seat{"n": game}, 5*time.Minute)
	for _, blip := range []map[string]*seat{
		{"n": nil}, {"n": game, "d": nil}, {"n": {Mode: "training"}}, {"n": {Mode: "job"}}, nil,
		{"n": game, "d": {Mode: "job"}, "e": {Mode: "loading", Profile: "qwen-video"}},
	} {
		w.see(blip, 30*time.Second)
		w.see(map[string]*seat{"n": game}, 5*time.Minute)
	}
	// The tailnet is gone from here for an hour.
	for i := 0; i < 120; i++ {
		w.round(nil, w.t)
		w.t = w.t.Add(30 * time.Second)
	}
	w.see(map[string]*seat{"n": game}, time.Minute)
	if len(w.log) != 1 || w.log[0].End != 0 || w.log[0].suggestion != toD {
		t.Fatalf("%+v", w.log)
	}
	last := w.t.Add(-30 * time.Second).Unix()
	w.see(nil, time.Minute)
	if len(w.lines()) != 0 {
		t.Fatal("still suggested after the game")
	}
	w.see(nil, 2*time.Minute)
	if len(w.log) != 1 || w.log[0].End != last || w.log[0].Done || w.saves != 2 {
		t.Fatalf("%+v, %d saves", w.log, w.saves)
	}
}

func TestARestartIsNotAnEnd(t *testing.T) {
	w := newWatch()
	w.see(map[string]*seat{"n": game}, 5*time.Minute)
	again := newWatch()
	again.t = w.t.Add(time.Hour)
	again.resume(w.log, again.t)
	again.round(nil, again.t)
	again.see(nil, 30*time.Second) // nardol came up before the game did
	again.see(map[string]*seat{"n": game}, time.Minute)
	if len(again.log) != 1 || again.log[0].End != 0 || len(again.lines()) != 1 {
		t.Fatalf("%+v", again.log)
	}
}

func TestTheWayBack(t *testing.T) {
	agreed := func(over map[string]*seat) *watch {
		w := newWatch()
		w.see(map[string]*seat{"n": game}, 5*time.Minute)
		w.see(map[string]*seat{"n": game, "d": {Mode: "loading", Profile: "muse"}}, 2*time.Minute)
		w.see(map[string]*seat{"n": game, "d": museOnD}, 30*time.Minute)
		if len(w.log) != 1 || !w.log[0].Done || w.log[0].Already {
			t.Fatalf("does not know it was done: %+v", w.log)
		}
		w.see(over, 5*time.Minute)
		return w
	}
	w := agreed(map[string]*seat{"d": museOnD})
	back := suggestion{Need: "coding", Title: "Coding", Home: "n", Seat: "d", Model: "free", Stops: "muse", Back: true}
	if got := w.lines(); len(got) != 1 || got[0] != back {
		t.Fatalf("%+v", got)
	}
	w.see(map[string]*seat{"d": museOnD}, 13*time.Hour)
	if len(w.lines()) != 0 {
		t.Fatal("asks forever")
	}
	// Gone back, given other work, or nardol is not ready yet.
	for _, over := range []map[string]*seat{nil, {"d": {Mode: "training"}}, {"d": {Mode: "serving", Profile: "small"}}, {"d": museOnD, "n": {Mode: "free"}}} {
		if got := agreed(over).lines(); len(got) != 0 {
			t.Errorf("%v: %+v", over, got)
		}
	}
	// What it stopped comes back, not an empty card.
	busy := &seat{Mode: "job"}
	w = newWatch()
	w.see(map[string]*seat{"n": game, "d": busy}, 5*time.Minute)
	w.see(map[string]*seat{"n": game, "d": busy, "e": museOnD}, 5*time.Minute)
	w.see(map[string]*seat{"d": busy, "e": museOnD}, 5*time.Minute)
	if got := w.lines(); len(got) != 1 || got[0].Seat != "e" || got[0].Model != "qwen-video" {
		t.Fatalf("%+v", got)
	}
}

func TestAModelThatNeverLoadsIsACause(t *testing.T) {
	w := newWatch()
	w.see(map[string]*seat{"n": {Mode: "loading", Profile: "muse"}}, 10*time.Minute)
	if len(w.log) != 0 {
		t.Fatal("a slow start is not a failure")
	}
	w.see(map[string]*seat{"n": {Mode: "loading", Profile: "muse"}}, 5*time.Minute)
	if got := w.lines(); len(got) != 1 || got[0].Cause != "failed" {
		t.Fatalf("%+v", got)
	}
}

func TestTheLogStaysShort(t *testing.T) {
	w := newWatch()
	for i := 0; i < keep+10; i++ {
		w.see(map[string]*seat{"n": game}, 4*time.Minute)
		w.see(nil, 4*time.Minute)
	}
	if len(w.log) != keep || len(w.answer()["log"].([]entry)) != 12 {
		t.Fatalf("%d entries", len(w.log))
	}
}

func TestReadLeavesOutWhatDoesNotAnswer(t *testing.T) {
	ok := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`{"seats":[{"id":"n","mode":"serving","profile":"muse","used_mib":1.5}]}`))
	}))
	defer ok.Close()
	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte(`<html>`)) }))
	defer bad.Close()
	got := read(context.Background(), map[string]string{"a": ok.URL, "b": bad.URL, "c": "http://127.0.0.1:1/seats"})
	if len(got) != 1 || got["n"].Profile != "muse" {
		t.Fatalf("read %+v", got)
	}
}
