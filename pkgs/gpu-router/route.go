package main

import (
	"fmt"
	"maps"
	"slices"
	"strings"
)

// The decision, and nothing else: what the cards say goes in, what to do with a
// card comes out. No clock and no network, so every situation can be a test.

type config struct {
	Listen []struct {
		Addr string `json:"addr"`
		// Everything that arrives here is this app's, whatever model it names.
		App string `json:"app"`
	} `json:"listen"`
	// How long a request may wait for a card that is loading or waking.
	Wait  int              `json:"wait_seconds"`
	Cards map[string]*card `json:"cards"`
	Apps  []*app           `json:"apps"`
}

type card struct {
	id     string
	Name   string `json:"name"`
	Status string `json:"status"` // its host's gpu-seatd
	URL    string `json:"url"`    // its model server
	// Only for a machine that can sleep.
	Lease     string `json:"lease"`
	MAC       string `json:"mac"`
	Broadcast string `json:"broadcast"`
	// What it can be set to serve, by the name its status gives.
	Models map[string]model `json:"models"`
}

type model struct {
	Served  string   `json:"served"` // the name its server knows it by
	Label   string   `json:"label"`
	Can     []string `json:"can"`
	Context int      `json:"context"`
}

// app is one thing that asks. Its cards are in order, each with the models that
// are good enough for it there. lib/gpu-router.nix works those out.
type app struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	// Named in lib/gpu-apps.nix. The others are one model's name each.
	Listed bool    `json:"listed"`
	Cards  []place `json:"cards"`
}

type place struct {
	Card   string   `json:"card"`
	Models []string `json:"models"`
}

// byHand is what the owner set over the order in lib/gpu-apps.nix. It is never
// changed in place: a change makes a new one.
type byHand struct {
	// An app and the one card it may use.
	Pins map[string]string `json:"pins"`
	// Cards that no app gets, unless it is pinned to one.
	Reserved []string `json:"reserved"`
}

// of is the cards an app has to choose from, and whether one was set for it.
func (h byHand) of(a *app) ([]place, bool) {
	id, set := h.Pins[a.ID]
	if !set {
		return a.Cards, false
	}
	return slices.DeleteFunc(slices.Clone(a.Cards), func(p place) bool { return p.Card != id }), true
}

func (h byHand) pin(a *app, card string) (byHand, error) {
	h.Pins = maps.Clone(h.Pins)
	if card == "" {
		delete(h.Pins, a.ID)
		return h, nil
	}
	if !slices.ContainsFunc(a.Cards, func(p place) bool { return p.Card == card }) {
		return h, fmt.Errorf("%s has nothing that %s can use", card, a.Title)
	}
	if h.Pins == nil {
		h.Pins = map[string]string{}
	}
	h.Pins[a.ID] = card
	return h, nil
}

func (h byHand) reserve(card string, on bool) byHand {
	h.Reserved = slices.DeleteFunc(slices.Clone(h.Reserved), func(c string) bool { return c == card })
	if on {
		h.Reserved = append(h.Reserved, card)
		slices.Sort(h.Reserved)
	}
	return h
}

// only is an app held to one of its models: same order, same pin. Nil when none
// of its cards has that model for it.
func (a *app) only(name string) *app {
	one, found := *a, false
	one.Cards = nil
	for _, p := range a.Cards {
		q := place{Card: p.Card}
		if slices.Contains(p.Models, name) {
			q.Models, found = []string{name}, true
		}
		one.Cards = append(one.Cards, q)
	}
	if !found {
		return nil
	}
	return &one
}

// reading is the part of gpu-seatd's answer that matters here. A card whose host
// does not answer has none.
type reading struct {
	ID      string `json:"id"`
	Mode    string `json:"mode"`
	Profile string `json:"profile"`
	// When a timed choice ends, in Unix time, and what comes back then.
	Until int64  `json:"until"`
	Back  string `json:"back"`
	// How hard it works: see usage.go.
	Watts  float64 `json:"watts"`
	LimitW float64 `json:"limit_w"`
}

// at is what a card that last said this does at another time, as far as that can
// be known. A choice that ran out meanwhile does not count any more.
func (r *reading) at(unix int64) *reading {
	switch {
	case r == nil || r.Until == 0 || unix < r.Until:
		return r
	case r.Back == "free":
		return &reading{ID: r.ID, Mode: "free"}
	case r.Back != "":
		return &reading{ID: r.ID, Mode: "serving", Profile: r.Back}
	}
	return nil
}

type state int

const (
	no     state = iota // not this card, and waiting will not change that
	maybe               // the same, or only for a moment: see `passing`
	asleep              // nobody answers, and it can be woken
	soon                // it is loading a model that will do
	ready
)

// judge says whether a card can take a request, and if not, why in words. `last`
// is what it did when its machine last answered: it wakes up doing the same, so
// one that had the wrong model is left asleep.
func judge(p place, c *card, r, last *reading, wants []string) (state, string) {
	// An app that was held to one of its models, and this card never has that.
	if len(p.Models) == 0 {
		return no, "does not have that model"
	}
	if r == nil {
		if c.MAC == "" {
			return no, "does not answer"
		}
		if last != nil {
			switch last.Mode {
			case "free":
				return no, "does not answer, and had no model loaded"
			case "serving", "loading":
				if st, why := judge(p, c, last, nil, wants); st == no {
					return no, "does not answer, and last " + why
				}
			}
		}
		return asleep, "does not answer"
	}
	switch r.Mode {
	case "serving":
	case "loading":
		// A machine that has just booted does not know yet which one.
		if r.Profile == "" {
			return soon, "is still loading its model"
		}
	case "gaming":
		return no, "has a game on"
	case "training", "trying":
		return no, "is used for training"
	case "job":
		return no, "is busy with a job"
	// Between two models, and while its machine boots, a card looks like these.
	case "other":
		return maybe, "is used by another program"
	case "free":
		return maybe, "has no model loaded"
	case "failed":
		return no, "has a model that stopped with an error"
	default:
		return no, "does not say what it is doing"
	}
	m, known := c.Models[r.Profile]
	if !known || !slices.Contains(p.Models, r.Profile) {
		name := m.Label
		if name == "" {
			name = "another model"
		}
		return no, fmt.Sprintf("serves %s, which is not for this", name)
	}
	for _, w := range wants {
		if !slices.Contains(m.Can, w) {
			return no, fmt.Sprintf("serves %s, which cannot take %s", m.Label, w)
		}
	}
	if r.Mode == "loading" {
		return soon, "is still loading its model"
	}
	return ready, ""
}

// possible says whether any card could ever take this, so that asking for the
// impossible is refused at once and not waited for.
func possible(a *app, cards map[string]*card, wants []string) bool {
	for _, p := range a.Cards {
		for _, name := range p.Models {
			ok := true
			for _, w := range wants {
				ok = ok && slices.Contains(cards[p.Card].Models[name].Can, w)
			}
			if ok {
				return true
			}
		}
	}
	return false
}

// common is what holds on every card an app can land on: the shortest window and
// what all of its models can do. An app that keeps to it never has to care.
func common(a *app, cards map[string]*card) (context int, can []string) {
	first := true
	for _, p := range a.Cards {
		for _, name := range p.Models {
			m := cards[p.Card].Models[name]
			if first {
				context, can, first = m.Context, slices.Clone(m.Can), false
				continue
			}
			context = min(context, m.Context)
			can = slices.DeleteFunc(can, func(c string) bool { return !slices.Contains(m.Can, c) })
		}
	}
	return context, can
}

func reasons(whys []string) string { return strings.Join(whys, "; ") }
