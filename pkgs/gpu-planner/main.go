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

// entry is one suggestion from when it came up until its cause ended.
type entry struct {
	suggestion
	At  int64 `json:"at"`
	End int64 `json:"end,omitempty"`
}

const (
	// A cause has to last. A model switch or one lost answer is not a cause.
	settle = 2 * time.Minute
	keep   = 50
)

type planner struct {
	mu    sync.Mutex
	since map[suggestion]time.Time
	log   []entry // oldest first; those without an end are open
	save  func([]entry)
}

// see takes one round of readings. A suggestion is made once it has held for
// `settle`, and is closed in the first round that no longer gives it.
func (p *planner) see(found []suggestion, now time.Time) {
	p.mu.Lock()
	defer p.mu.Unlock()
	current := map[suggestion]time.Time{}
	for _, s := range found {
		current[s] = now
		if at, ok := p.since[s]; ok {
			current[s] = at
		}
	}
	p.since = current
	changed := false
	open := map[suggestion]bool{}
	for i := range p.log {
		e := &p.log[i]
		if e.End != 0 {
			continue
		}
		if _, still := current[e.suggestion]; still {
			open[e.suggestion] = true
			continue
		}
		e.End, changed = now.Unix(), true
		log.Printf("over: %s", line(e.suggestion))
	}
	for _, s := range found {
		if !open[s] && now.Sub(current[s]) >= settle {
			p.log = append(p.log, entry{suggestion: s, At: now.Unix()})
			changed = true
			log.Printf("would: %s", line(s))
		}
	}
	if len(p.log) > keep {
		p.log = p.log[len(p.log)-keep:]
	}
	if changed && p.save != nil {
		p.save(p.log)
	}
}

func line(s suggestion) string {
	b, _ := json.Marshal(s)
	return string(b)
}

// answer is what the menu and the app read: what holds now, and the newest log
// entries first.
func (p *planner) answer() map[string]any {
	p.mu.Lock()
	defer p.mu.Unlock()
	now, past := []entry{}, []entry{}
	for i := len(p.log) - 1; i >= 0; i-- {
		if e := p.log[i]; e.End == 0 {
			now = append(now, e)
		} else if len(past) < 12 {
			past = append(past, e)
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
	p := &planner{}
	if *state != "" {
		if raw, err := os.ReadFile(*state); err == nil {
			if err := json.Unmarshal(raw, &p.log); err != nil {
				log.Printf("starting a new log: %v", err)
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
		// Still true after the restart or not, the first round decides; it does
		// not have to settle again.
		p.since = map[suggestion]time.Time{}
		for _, e := range p.log {
			if e.End == 0 {
				p.since[e.suggestion] = time.Unix(e.At, 0)
			}
		}
	}
	go func() {
		for {
			p.see(plan(c.Needs, read(context.Background(), c.Hosts)), time.Now())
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
