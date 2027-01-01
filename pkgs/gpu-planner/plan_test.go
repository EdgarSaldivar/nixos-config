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
	game := &seat{Mode: "gaming"}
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

func TestASuggestionHasToHold(t *testing.T) {
	saves := 0
	p := &planner{save: func([]entry) { saves++ }}
	s := suggestion{Need: "coding", Cause: "gaming", Seat: "d"}
	t0 := time.Unix(1000, 0)
	at := func(sec int, found ...suggestion) map[string]any {
		p.see(found, t0.Add(time.Duration(sec)*time.Second))
		return p.answer()
	}
	open := func(a map[string]any) int { return len(a["now"].([]entry)) }
	if open(at(0, s)) != 0 || open(at(60, s)) != 0 {
		t.Fatal("suggested at once")
	}
	at(90) // gone for one round, so it starts again
	if open(at(100, s)) != 0 || open(at(130, s)) != 0 {
		t.Fatal("counted the time before it went away")
	}
	if open(at(220, s)) != 1 || open(at(250, s)) != 1 || len(p.log) != 1 {
		t.Fatal("not suggested, or twice")
	}
	a := at(300)
	if past := a["log"].([]entry); open(a) != 0 || len(past) != 1 || past[0].At != 1220 || past[0].End != 1300 {
		t.Fatalf("did not close it: %+v", a)
	}
	if saves != 2 {
		t.Fatalf("saved %d times", saves)
	}
	for i := 0; i < 2*keep; i++ {
		at(1000+1000*i, s)
		at(1000+1000*i+500, s)
		at(1000 + 1000*i + 600)
	}
	if len(p.log) != keep {
		t.Fatalf("the log grew to %d", len(p.log))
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
