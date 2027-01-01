package main

// The decision, and nothing else: readings in, suggestions out. No clock, no
// network and no memory, so every situation can be written down as a test.

// need is one thing the cards are for. lib/gpu-needs.nix holds the real list.
type need struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	// Serving any of these, on any card, means the need is met.
	MetBy []string `json:"met_by"`
	// Where it can run, in order. The first is its home.
	Cards []place `json:"cards"`
}

type place struct {
	Seat  string `json:"seat"`
	Model string `json:"model"`
}

// seat is the part of gpu-seatd's answer a decision uses. A card whose host
// does not answer has no reading at all.
type seat struct {
	ID      string `json:"id"`
	Mode    string `json:"mode"`
	Profile string `json:"profile"`
	Name    string `json:"name"`
	Paused  string `json:"paused"`
	Waiting int    `json:"waiting"`
}

type suggestion struct {
	Need  string `json:"need"`
	Title string `json:"title"`
	// The home card, and why it cannot do this now: gaming, training, job,
	// failed or away.
	Home  string `json:"home"`
	Cause string `json:"cause"`
	// The card that should do it. Empty when none can.
	Seat  string `json:"seat,omitempty"`
	Model string `json:"model,omitempty"`
	// That card already serves what is needed, so nothing has to change.
	Already bool `json:"already,omitempty"`
	// What serving it there would stop.
	Stops string `json:"stops,omitempty"`
	// The home card works again, and Seat still does what was agreed to
	// meanwhile. Model is then what it did before, or "free".
	Back bool `json:"back,omitempty"`
}

// goBack is the other half of an episode somebody agreed to, or nothing once
// the card was given something else.
func goBack(needs []need, e entry, now map[string]*seat) (suggestion, bool) {
	s := e.suggestion
	for _, n := range needs {
		if n.ID == s.Need && serves(now[s.Home], n.MetBy) && serves(now[s.Seat], []string{s.Model}) {
			s.Cause, s.Model, s.Stops, s.Back = "", s.Stops, s.Model, true
			if s.Model == "" {
				s.Model = "free"
			}
			return s, true
		}
	}
	return suggestion{}, false
}

// cause says why a home card cannot do its work. A card that serves something
// else or was left free is somebody's choice, which is never a cause.
func cause(s *seat) string {
	if s == nil {
		return "away"
	}
	switch s.Mode {
	case "gaming", "failed":
		return s.Mode
	case "training", "trying":
		return "training"
	case "job", "other":
		return "job"
	case "unknown":
		return "away"
	}
	return ""
}

func serves(s *seat, models []string) bool {
	if s == nil || (s.Mode != "serving" && s.Mode != "loading") {
		return false
	}
	for _, m := range models {
		if s.Profile == m {
			return true
		}
	}
	return false
}

// plan goes through the needs in order, most important first. A card given to
// one need counts as serving it for the needs after it.
func plan(needs []need, read map[string]*seat) []suggestion {
	now := map[string]*seat{}
	for id, s := range read {
		now[id] = s
	}
	var out []suggestion
	for i, n := range needs {
		if len(n.Cards) == 0 {
			continue
		}
		home := n.Cards[0].Seat
		why := cause(now[home])
		if why == "" {
			continue
		}
		s := suggestion{Need: n.ID, Title: n.Title, Home: home, Cause: why}
		if at := metAt(n, now); at != "" {
			s.Seat, s.Model, s.Already = at, now[at].Profile, true
		} else if p, ok := pick(needs, i, now); ok {
			s.Seat, s.Model = p.Seat, p.Model
			if now[p.Seat].Mode != "free" {
				s.Stops = now[p.Seat].Profile
			}
			now[p.Seat] = &seat{ID: p.Seat, Mode: "serving", Profile: p.Model}
		}
		out = append(out, s)
	}
	return out
}

// metAt is the card that already meets a need. Its own cards come first.
func metAt(n need, now map[string]*seat) string {
	for _, p := range n.Cards {
		if serves(now[p.Seat], n.MetBy) {
			return p.Seat
		}
	}
	return ""
}

// pick finds the card to change for need i: an empty one first, then one whose
// model no need that matters as much or more would miss.
func pick(needs []need, i int, now map[string]*seat) (place, bool) {
	for _, p := range needs[i].Cards[1:] {
		// A paused or waiting run was promised the card.
		if s := now[p.Seat]; s != nil && s.Mode == "free" && s.Paused == "" && s.Waiting == 0 {
			return p, true
		}
	}
	for _, p := range needs[i].Cards[1:] {
		if s := now[p.Seat]; s != nil && s.Mode == "serving" && !missed(needs[:i], p.Seat, now) {
			return p, true
		}
	}
	return place{}, false
}

// missed says whether one of these needs is met on this card and nowhere else.
func missed(needs []need, id string, now map[string]*seat) bool {
	for _, n := range needs {
		if !serves(now[id], n.MetBy) {
			continue
		}
		elsewhere := false
		for _, p := range n.Cards {
			elsewhere = elsewhere || (p.Seat != id && serves(now[p.Seat], n.MetBy))
		}
		if !elsewhere {
			return true
		}
	}
	return false
}
