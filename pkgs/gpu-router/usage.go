package main

import (
	"bytes"
	"cmp"
	"encoding/json"
	"io"
	"log"
	"maps"
	"net/http"
	"os"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
)

// Who used the cards, and how hard the cards worked. Counts only: nothing that
// was asked or answered is looked at beyond the token counts a server adds.
//
// An app that talks to a card without this router is not among the apps, but its
// work is in the card's own hours.

const (
	keepDays = 30
	// A reading every so often stands for the time since the one before.
	sampling = 15 * time.Second
	// Of its power limit. Every card here idles below 15% with a model loaded and
	// is far above this while it works. What nvidia-smi calls utilization is no
	// use: an idle 4090 can say 29% for hours.
	working = 0.3
)

type tally struct {
	Requests int64 `json:"requests"`
	Failed   int64 `json:"failed,omitempty"`
	Read     int64 `json:"read,omitempty"` // tokens, where the server counts them
	Wrote    int64 `json:"wrote,omitempty"`
	// Of the answers that came word by word with a count: how long they took from
	// the first word, which is what "fast" means to a reader.
	Timed   int64            `json:"timed,omitempty"`
	TimedMS int64            `json:"timed_ms,omitempty"`
	Cards   map[string]int64 `json:"cards,omitempty"`
}

type day struct {
	Day  string            `json:"day"`
	Apps map[string]*tally `json:"apps"`
	// Card -> mode, or "working" -> seconds.
	Cards map[string]map[string]int64 `json:"cards"`
}

type usage struct {
	mu    sync.Mutex
	days  []*day // oldest first
	file  string
	dirty bool
	saves sync.Mutex // one at a time
	now   func() time.Time
}

func newUsage() *usage { return &usage{now: time.Now} }

// today is the current day, started when it is not there yet. Call with mu held.
func (u *usage) today() *day {
	name := u.now().Format(time.DateOnly)
	u.dirty = true
	if n := len(u.days); n > 0 && u.days[n-1].Day == name {
		return u.days[n-1]
	}
	d := &day{Day: name, Apps: map[string]*tally{}, Cards: map[string]map[string]int64{}}
	u.days = append(u.days, d)
	if n := len(u.days); n > keepDays {
		u.days = slices.Clone(u.days[n-keepDays:])
	}
	return d
}

func (d *day) app(id string) *tally {
	if d.Apps[id] == nil {
		d.Apps[id] = &tally{Cards: map[string]int64{}}
	}
	return d.Apps[id]
}

func (u *usage) request(app, card string, add tally) {
	u.mu.Lock()
	defer u.mu.Unlock()
	t := u.today().app(app)
	t.add(&add)
	t.Requests++
	if card != "" {
		t.Cards[card]++
	}
}

func (t *tally) add(x *tally) {
	t.Requests += x.Requests
	t.Failed += x.Failed
	t.Read += x.Read
	t.Wrote += x.Wrote
	t.Timed += x.Timed
	t.TimedMS += x.TimedMS
	for c, n := range x.Cards {
		t.Cards[c] += n
	}
}

var plain = regexp.MustCompile(`^[a-z0-9-]{1,40}$`)

func (u *usage) sample(card string, now *reading, span time.Duration) {
	mode, busy := "off", false
	if now != nil {
		mode = now.Mode
		busy = now.LimitW > 0 && now.Watts >= working*now.LimitW
	}
	if !plain.MatchString(card) || !plain.MatchString(mode) {
		return
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	d := u.today()
	if d.Cards[card] == nil {
		if len(d.Cards) >= 64 {
			return
		}
		d.Cards[card] = map[string]int64{}
	}
	d.Cards[card][mode] += int64(span.Seconds())
	if busy {
		d.Cards[card]["working"] += int64(span.Seconds())
	}
}

func (u *usage) load(file string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.file = file
	raw, err := os.ReadFile(file)
	var old []*day
	if err == nil {
		err = json.Unmarshal(raw, &old)
	}
	if err != nil {
		if !os.IsNotExist(err) {
			log.Printf("the usage so far is lost: %v", err)
		}
		return
	}
	for _, d := range old {
		if d == nil || d.Apps == nil || d.Cards == nil {
			continue
		}
		maps.DeleteFunc(d.Apps, func(_ string, t *tally) bool { return t == nil })
		maps.DeleteFunc(d.Cards, func(_ string, m map[string]int64) bool { return m == nil })
		for _, t := range d.Apps {
			if t.Cards == nil {
				t.Cards = map[string]int64{}
			}
		}
		u.days = append(u.days, d)
	}
}

func (u *usage) save() {
	u.saves.Lock()
	defer u.saves.Unlock()
	u.mu.Lock()
	if u.file == "" || !u.dirty {
		u.mu.Unlock()
		return
	}
	raw, err := json.Marshal(u.days)
	u.dirty = false
	u.mu.Unlock()
	if err == nil {
		if err = os.WriteFile(u.file+".new", raw, 0o600); err == nil {
			err = os.Rename(u.file+".new", u.file)
		}
	}
	if err != nil {
		log.Printf("could not keep the usage: %v", err)
	}
}

// What /usage answers, added up so that a menu only has to print it.
type appUse struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Requests int64  `json:"requests"`
	Failed   int64  `json:"failed"`
	Read     int64  `json:"read"`
	Wrote    int64  `json:"wrote"`
	// Tokens a second while it wrote, or nothing when no server said.
	Speed int64 `json:"speed,omitempty"`
	// The card that took most of them.
	Card string `json:"card,omitempty"`
}

type cardUse struct {
	Card    string           `json:"card"`
	Working int64            `json:"working"` // seconds
	Modes   map[string]int64 `json:"modes"`
}

type span struct {
	Apps  []appUse  `json:"apps"`
	Cards []cardUse `json:"cards"`
}

type bar struct {
	Day   string           `json:"day"`
	Apps  map[string]int64 `json:"apps"`  // requests
	Cards map[string]int64 `json:"cards"` // seconds at work
}

func (u *usage) report(titles map[string]string) map[string]any {
	u.mu.Lock()
	defer u.mu.Unlock()
	now := u.now()
	bars := []bar{}
	var week, today []*day
	for i := 6; i >= 0; i-- {
		// By the calendar: a day with a clock change is not 24 hours long.
		b := bar{Day: now.AddDate(0, 0, -i).Format(time.DateOnly), Apps: map[string]int64{}, Cards: map[string]int64{}}
		for _, d := range u.days {
			if d.Day != b.Day {
				continue
			}
			week = append(week, d)
			if i == 0 {
				today = append(today, d)
			}
			for id, t := range d.Apps {
				b.Apps[id] += t.Requests // a clock set back can make a day twice
			}
			for id, m := range d.Cards {
				b.Cards[id] += m["working"]
			}
		}
		bars = append(bars, b)
	}
	return map[string]any{"today": sum(today, titles), "week": sum(week, titles), "days": bars}
}

func sum(days []*day, titles map[string]string) span {
	apps, cards := map[string]*tally{}, map[string]map[string]int64{}
	for _, d := range days {
		for id, t := range d.Apps {
			if apps[id] == nil {
				apps[id] = &tally{Cards: map[string]int64{}}
			}
			apps[id].add(t)
		}
		for id, m := range d.Cards {
			if cards[id] == nil {
				cards[id] = map[string]int64{}
			}
			for k, n := range m {
				cards[id][k] += n
			}
		}
	}
	out := span{Apps: []appUse{}, Cards: []cardUse{}}
	for _, id := range slices.Sorted(maps.Keys(apps)) {
		t := apps[id]
		title := titles[id]
		if title == "" {
			title = id // an app that is not on the list any more
		}
		a := appUse{ID: id, Title: title, Requests: t.Requests, Failed: t.Failed, Read: t.Read, Wrote: t.Wrote}
		if t.TimedMS > 0 {
			a.Speed = t.Timed * 1000 / t.TimedMS
		}
		for _, c := range slices.Sorted(maps.Keys(t.Cards)) {
			if a.Card == "" || t.Cards[c] > t.Cards[a.Card] {
				a.Card = c
			}
		}
		out.Apps = append(out.Apps, a)
	}
	slices.SortStableFunc(out.Apps, func(a, b appUse) int { return cmp.Compare(b.Requests, a.Requests) })
	for _, id := range slices.Sorted(maps.Keys(cards)) {
		m := cards[id]
		c := cardUse{Card: id, Working: m["working"], Modes: m}
		delete(m, "working")
		out.Cards = append(out.Cards, c)
	}
	return out
}

// meter passes an answer on as it comes and reads the count at its end.
type meter struct {
	io.ReadCloser
	stream bool
	first  time.Time
	tail   []byte
	broken bool // it ended before its end
	once   sync.Once
	done   func(t tally, broken bool)
}

// The count is in the last lines of an answer.
const tailSize = 16 << 10

func (m *meter) Read(p []byte) (int, error) {
	n, err := m.ReadCloser.Read(p)
	if n > 0 {
		if m.first.IsZero() {
			m.first = time.Now()
		}
		m.tail = append(m.tail, p[:n]...)
		if x := len(m.tail) - tailSize; x > 0 {
			m.tail = m.tail[:copy(m.tail, m.tail[x:])]
		}
	}
	m.broken = m.broken || err != nil && err != io.EOF
	return n, err
}

func (m *meter) Close() error {
	m.once.Do(func() {
		t := counted(m.tail)
		if took := time.Since(m.first); m.stream && t.Wrote > 0 && took >= 50*time.Millisecond {
			t.Timed, t.TimedMS = t.Wrote, took.Milliseconds()
		}
		m.done(t, m.broken)
	})
	return m.ReadCloser.Close()
}

// counted reads the last "usage" object. In what a model wrote the quotes around
// that word are escaped, so it cannot be taken for one.
func counted(tail []byte) tally {
	key := []byte(`"usage"`)
	for at := len(tail); ; {
		at = bytes.LastIndex(tail[:at], key)
		if at < 0 {
			return tally{}
		}
		rest, ok := bytes.CutPrefix(bytes.TrimLeft(tail[at+len(key):], " \n\t\r"), []byte(":"))
		var n struct {
			Prompt     int64 `json:"prompt_tokens"`
			Completion int64 `json:"completion_tokens"`
			Input      int64 `json:"input_tokens"`
			Output     int64 `json:"output_tokens"`
		}
		if ok && json.NewDecoder(bytes.NewReader(rest)).Decode(&n) == nil {
			t := tally{Read: max(n.Prompt, n.Input), Wrote: max(n.Completion, n.Output)}
			if t.Read > 0 || t.Wrote > 0 {
				// A broken server must not spoil the sums for a month.
				t.Read, t.Wrote = min(max(t.Read, 0), 1<<24), min(max(t.Wrote, 0), 1<<24)
				return t
			}
		}
	}
}

func streams(p *http.Response) bool {
	return strings.HasPrefix(p.Header.Get("Content-Type"), "text/event-stream")
}

// watch keeps the readings fresh, so that what a machine did before it went to
// sleep is known, and counts the cards' hours from them.
func (r *router) watch() {
	byHost := map[string]*card{}
	for _, c := range r.conf.Cards {
		byHost[c.Status] = c
	}
	last := time.Now()
	// The first reading is at once and counts for nothing.
	for n := 0; ; n++ {
		// This machine's own pauses do not count as work of a card.
		took := min(time.Since(last).Round(time.Second), 2*sampling)
		last = time.Now()
		var wg sync.WaitGroup
		for status, c := range byHost {
			wg.Go(func() {
				r.read(c, "", false)
				h := r.hosts[status]
				h.Lock()
				now := map[string]*reading{}
				for id := range h.last {
					now[id] = h.cards[id]
				}
				h.Unlock()
				for id, s := range now {
					if took > 0 {
						r.usage.sample(id, s, took)
					}
				}
			})
		}
		wg.Wait()
		if n%4 == 0 {
			r.usage.save()
		}
		time.Sleep(sampling)
	}
}
