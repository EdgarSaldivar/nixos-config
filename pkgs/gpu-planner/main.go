// gpu-planner: what Auto would do, without doing it.
//
// It reads every host's gpu-seatd, works out which card could take over when
// another is busy (plan.go), and answers GET /plan with that and a short log.
//
// ⛔ IT CHANGES NOTHING AND HAS NO MEANS TO. No SSH key, no command, no other
// endpoint. This is the trial the owner asked for before any card is on Auto:
// its log is compared with what they would have done themselves.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type config struct {
	Hosts map[string]string `json:"hosts"` // name -> address of its gpu-seatd
	Needs []need            `json:"needs"`
}

// entry is one time a need's home card could not do its work, from when that had
// lasted long enough until it was over. It holds what Auto would have done.
type entry struct {
	suggestion
	At  int64 `json:"at"`
	End int64 `json:"end,omitempty"`
	// Somebody did just that.
	Done bool `json:"done,omitempty"`
}

const (
	// A cause has to last, and so has its end. A model switch, a run that gives
	// way to the next one or a lost answer is neither.
	settle = 2 * time.Minute
	// No model here takes this long. systemd says "activating" between two
	// failed starts too, so one that keeps dying never reads as failed.
	stuck = 10 * time.Minute
	// After this the card's new work is simply what it does.
	offerBack = 12 * time.Hour
	keep      = 50
)

type planner struct {
	needs   []need
	mu      sync.Mutex
	since   map[string]time.Time // need -> when its home card stopped serving it
	seen    map[string]time.Time // need -> the last round that still found so
	loading map[string]time.Time // card -> since when it loads
	now     []suggestion
	log     []entry // oldest first; those without an end are open
	save    func([]entry)
}

// resume takes up a log from before a restart. What was open stays open unless
// it is really over: the readings decide, not the restart.
func (p *planner) resume(l []entry, now time.Time) {
	p.log = l
	for _, e := range l {
		if e.End == 0 {
			p.since[e.Need], p.seen[e.Need] = time.Unix(e.At, 0), now
		}
	}
}

func newPlanner(needs []need) *planner {
	return &planner{needs: needs, since: map[string]time.Time{}, seen: map[string]time.Time{}, loading: map[string]time.Time{}}
}

// round judges one set of readings.
func (p *planner) round(read map[string]*seat, now time.Time) {
	// Nobody answers: that is this host's own network, not five cards.
	if len(read) == 0 {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	for id, s := range read {
		if s.Mode != "loading" {
			delete(p.loading, id)
		} else if at, ok := p.loading[id]; !ok {
			p.loading[id] = now
		} else if now.Sub(at) >= stuck {
			s.Mode = "failed"
		}
	}

	changed := false
	p.now = nil
	found := map[string]bool{}
	for _, s := range plan(p.needs, read) {
		found[s.Need] = true
		if _, ok := p.since[s.Need]; !ok {
			p.since[s.Need] = now
		}
		p.seen[s.Need] = now
		e := p.open(s.Need)
		if e == nil {
			if now.Sub(p.since[s.Need]) < settle {
				continue
			}
			p.log = append(p.log, entry{suggestion: s, At: now.Unix()})
			changed = true
			log.Printf("would: %s", line(s))
		} else if !e.Done && !e.Already && s.Already && s.Seat == e.Seat && s.Model == e.Model {
			e.Done, changed = true, true
			log.Printf("done by someone: %s", line(e.suggestion))
		} else if e.Seat == "" && s.Seat != "" {
			// Nothing could take it at first, and now something can.
			e.suggestion, changed = s, true
			log.Printf("would: %s", line(s))
		}
		p.now = append(p.now, s)
	}
	for id := range p.since {
		if found[id] {
			continue
		}
		e := p.open(id)
		if e == nil {
			delete(p.since, id)
		} else if now.Sub(p.seen[id]) >= settle {
			e.End, changed = p.seen[id].Unix(), true
			delete(p.since, id)
			log.Printf("over: %s", line(e.suggestion))
		}
	}
	p.back(read, now, found)
	if len(p.log) > keep {
		p.log = p.log[len(p.log)-keep:]
	}
	if changed && p.save != nil {
		p.save(p.log)
	}
}

// back offers the way back from the newest episode of each need.
func (p *planner) back(read map[string]*seat, now time.Time, found map[string]bool) {
	for i := len(p.log) - 1; i >= 0; i-- {
		e := p.log[i]
		if found[e.Need] {
			continue
		}
		found[e.Need] = true
		if e.End == 0 || !e.Done || now.Sub(time.Unix(e.End, 0)) > offerBack {
			continue
		}
		if s, ok := goBack(p.needs, e, read); ok {
			p.now = append(p.now, s)
		}
	}
}

func (p *planner) open(need string) *entry {
	for i := len(p.log) - 1; i >= 0; i-- {
		if p.log[i].Need == need && p.log[i].End == 0 {
			return &p.log[i]
		}
	}
	return nil
}

func line(s suggestion) string {
	b, _ := json.Marshal(s)
	return string(b)
}

// answer is what the menu and the app read: what holds now, and the newest
// finished entries first.
func (p *planner) answer() map[string]any {
	p.mu.Lock()
	defer p.mu.Unlock()
	now, past := append([]suggestion{}, p.now...), []entry{}
	for i := len(p.log) - 1; i >= 0 && len(past) < 12; i-- {
		if p.log[i].End != 0 {
			past = append(past, p.log[i])
		}
	}
	return map[string]any{"now": now, "log": past}
}

// read asks every host at once. One that does not answer leaves its cards out.
func read(ctx context.Context, hosts map[string]string) map[string]*seat {
	var mu sync.Mutex
	var wg sync.WaitGroup
	out := map[string]*seat{}
	for _, url := range hosts {
		wg.Add(1)
		go func() {
			defer wg.Done()
			ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
			defer cancel()
			req, err := http.NewRequestWithContext(ctx, "GET", url, nil)
			if err != nil {
				return
			}
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				return
			}
			defer resp.Body.Close()
			var body struct {
				Seats []seat `json:"seats"`
			}
			if resp.StatusCode != 200 || json.NewDecoder(http.MaxBytesReader(nil, resp.Body, 1<<20)).Decode(&body) != nil {
				return
			}
			mu.Lock()
			defer mu.Unlock()
			for i := range body.Seats {
				out[body.Seats[i].ID] = &body.Seats[i]
			}
		}()
	}
	wg.Wait()
	return out
}

func main() {
	listen := flag.String("listen", "127.0.0.1:8004", "address to answer on")
	file := flag.String("config", "", "hosts and needs, as JSON")
	state := flag.String("state", "", "where the log is kept over a restart")
	every := flag.Duration("every", 30*time.Second, "how often the cards are read")
	flag.Parse()

	var c config
	raw, err := os.ReadFile(*file)
	if err == nil {
		err = json.Unmarshal(raw, &c)
	}
	if err != nil {
		log.Fatalf("config: %v", err)
	}
	p := newPlanner(c.Needs)
	if *state != "" {
		if raw, err := os.ReadFile(*state); err == nil {
			var l []entry
			if err := json.Unmarshal(raw, &l); err != nil {
				log.Printf("starting a new log: %v", err)
			} else {
				p.resume(l, time.Now())
			}
		}
		p.save = func(l []entry) {
			raw, _ := json.Marshal(l)
			tmp := filepath.Join(filepath.Dir(*state), ".new")
			if err := os.WriteFile(tmp, raw, 0o644); err != nil {
				log.Print(err)
			} else if err := os.Rename(tmp, *state); err != nil {
				log.Print(err)
			}
		}
	}
	go func() {
		for {
			p.round(read(context.Background(), c.Hosts), time.Now())
			time.Sleep(*every)
		}
	}()
	mux := http.NewServeMux()
	mux.HandleFunc("GET /plan", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(p.answer())
	})
	srv := &http.Server{Addr: *listen, Handler: mux, ReadTimeout: 5 * time.Second, WriteTimeout: 5 * time.Second}
	log.Fatal(srv.ListenAndServe())
}
