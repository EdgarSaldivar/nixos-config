package main

import (
	"fmt"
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
	Wake   bool    `json:"wake"`
	Cards  []place `json:"cards"`
}

type place struct {
	Card   string   `json:"card"`
	Models []string `json:"models"`
}

// reading is the part of gpu-seatd's answer that matters here. A card whose host
// does not answer has none.
type reading struct {
	ID      string `json:"id"`
	Mode    string `json:"mode"`
	Profile string `json:"profile"`
}

type state int

const (
	no     state = iota // not this card, and waiting will not change that
	maybe               // the same, or only for a moment: see `passing`
	asleep              // nobody answers, and it can be woken
	soon                // it is loading a model that will do
	ready
)

// judge says whether a card can take a request, and if not, why in words.
func judge(a *app, p place, c *card, r *reading, wants []string) (state, string) {
	if r == nil {
		if a.Wake && c.MAC != "" {
			return asleep, "does not answer"
		}
		return no, "does not answer"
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
