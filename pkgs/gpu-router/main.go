// gpu-router: one address for the models on every GPU card.
//
// An app asks for itself by name ("home", "coding"). Its request goes to the
// first of its cards that serves a model good enough for it right now. The apps
// are data (lib/gpu-apps.nix) and the decision is route.go.
//
// Three rules drive the rest:
//
//  1. IT LOADS, STOPS AND MOVES NOTHING. It uses what is running. The one thing
//     it may do to a machine is wake it, when no card that is awake will do.
//
//  2. NEVER REPLAY A REQUEST THAT MAY HAVE REACHED A MODEL. A completion can call
//     tools, and a light switched twice is worse than an error. Another card is
//     tried only while nothing has been sent.
//
//  3. ASK THE CARD EVERY TIME. Its own status says which model it serves and
//     /health whether that one answers. A server accepts connections long before
//     its weights are loaded, so connecting proves nothing.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	maxBody = 128 << 20 // one request; a minute of video fits
	maxHeld = 384 << 20 // all requests together: this host also runs the cluster
	rewake  = 20 * time.Second
	// How long a card may look empty while it changes its model. One that was
	// left empty costs an app that much before it is told.
	passing = 20 * time.Second
	// The slowest model is there in 2.5 minutes. gpu-seatd calls one that hangs
	// "loading" too, and nothing good comes of waiting for that.
	stuck = 5 * time.Minute
)

// What may be asked of a model server. Everything else some engines have, such
// as loading an adapter or sleeping, is not for apps.
var paths = []string{
	"/v1/chat/completions", "/v1/completions", "/v1/responses", "/v1/messages",
	"/v1/messages/count_tokens", "/tokenize", "/detokenize",
}

type router struct {
	conf config
	apps map[string]*app
	wait time.Duration
	poll time.Duration
	pass time.Duration
	slow time.Duration
	// How long a machine's answer counts as new.
	fresh time.Duration
	held  atomic.Int64

	mu    sync.Mutex
	hosts map[string]*host // by status address
	woken map[string]time.Time
	use   map[string]*use
	usage *usage
	// What each app and model is called.
	titles map[string]string
	set    byHand
	file   string // where that is kept; empty in a test
}

// host keeps one machine's last answer for a moment, so that a burst asks once.
type host struct {
	sync.Mutex
	at     time.Time
	cards  map[string]*reading  // nil when it did not answer
	last   map[string]*reading  // its last answer, however long ago
	since  map[string]time.Time // when each card was first seen doing what it does
	missed int                  // questions without an answer since
	asking chan struct{}        // closed when the question on its way is answered
}

type use struct {
	Active int    `json:"active"`
	Last   int64  `json:"last,omitempty"`
	On     string `json:"on,omitempty"`
}

// over sends one request over one connection that is open already.
//
// ⛔ NO KEPT CONNECTIONS. Go sends a request again by itself when a connection it
// kept turns out to be closed, and some headers make it do so for a POST too.
func over(conn net.Conn) *http.Transport {
	var once sync.Once
	return &http.Transport{DisableKeepAlives: true, DisableCompression: true,
		DialContext: func(context.Context, string, string) (c net.Conn, err error) {
			err = errors.New("the one connection is used up")
			once.Do(func() { c, err = conn, nil })
			return c, err
		}}
}

var (
	dial = (&net.Dialer{Timeout: 2 * time.Second}).DialContext
	ask  = &http.Client{
		Transport:     &http.Transport{DialContext: dial, IdleConnTimeout: 30 * time.Second},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
)

func newRouter(c config) (*router, error) {
	r := &router{
		conf: c, apps: map[string]*app{}, wait: time.Duration(c.Wait) * time.Second, poll: time.Second, pass: passing, slow: stuck, fresh: time.Second,
		hosts: map[string]*host{}, woken: map[string]time.Time{}, use: map[string]*use{}, usage: newUsage(), titles: map[string]string{},
	}
	for id, x := range c.Cards {
		x.id = id
		r.hosts[x.Status] = &host{}
	}
	for _, a := range c.Apps {
		if r.apps[a.ID] != nil {
			return nil, fmt.Errorf("%s is there twice", a.ID)
		}
		r.apps[a.ID], r.use[a.ID] = a, &use{}
		r.titles[a.ID] = a.Title
		for _, p := range a.Cards {
			if c.Cards[p.Card] == nil {
				return nil, fmt.Errorf("%s: no card %s", a.ID, p.Card)
			}
		}
	}
	for _, l := range c.Listen {
		if l.App != "" && r.apps[l.App] == nil {
			return nil, fmt.Errorf("%s: no app %s", l.Addr, l.App)
		}
	}
	return r, nil
}

// seen is what is known about a card.
type seen struct {
	now, last *reading // now is nil when there is no answer
	since     time.Time
	missed    int
	skipped   bool
}

// read asks a card's machine what the card does.
//
// With `quick` it does not wait for a machine that did not answer last time: one
// that is off must not cost every request its silence. `skipped` says that it
// did so; the question goes out all the same, for the next one to read.
func (r *router) read(c *card, id string, quick bool) seen {
	h := r.hosts[c.Status]
	h.Lock()
	if time.Since(h.at) > r.fresh {
		if h.asking == nil {
			h.asking = make(chan struct{})
			go h.ask(c.Status)
		}
		if quick && !h.at.IsZero() && h.cards == nil {
			defer h.Unlock()
			return seen{last: h.last[id].at(time.Now().Unix()), missed: h.missed, skipped: true}
		}
		wait := h.asking
		h.Unlock()
		<-wait
		h.Lock()
	}
	defer h.Unlock()
	return seen{now: h.cards[id], last: h.last[id].at(time.Now().Unix()), since: h.since[id], missed: h.missed}
}

func (h *host) ask(url string) {
	// Not one caller's context: others wait for this answer too.
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	var body struct {
		Seats []*reading `json:"seats"`
	}
	var cards map[string]*reading
	if raw, err := get(ctx, url); err == nil && json.Unmarshal(raw, &body) == nil {
		cards = map[string]*reading{}
		for _, s := range body.Seats {
			if s != nil {
				cards[s.ID] = s
			}
		}
	}
	h.Lock()
	defer h.Unlock()
	h.at = time.Now()
	if cards == nil {
		h.missed++
	} else {
		since := map[string]time.Time{}
		for id, now := range cards {
			since[id] = h.at
			// Neither a lost answer nor the next try of a model that keeps crashing
			// is a new start.
			if old := h.last[id]; old != nil && old.Mode == now.Mode && (old.Profile == now.Profile || now.Mode == "loading") {
				since[id] = h.since[id]
			}
		}
		h.last, h.since, h.missed = cards, since, 0
	}
	h.cards = cards
	close(h.asking)
	h.asking = nil
}

func get(ctx context.Context, url string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", url, nil)
	if err != nil {
		return nil, err
	}
	resp, err := ask.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err == nil && resp.StatusCode != http.StatusOK {
		err = errors.New(resp.Status)
	}
	return raw, err
}

func (r *router) healthy(ctx context.Context, c *card) bool {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	_, err := get(ctx, c.URL+"/health")
	return err == nil
}

// find waits for a card that can take this now, and holds its machine awake.
// The cards' own order decides; a later one that is ready beats an earlier one
// that is not. The connection is open: a model that stops in this very moment
// refuses it while another card can still be asked. The error is for the person
// who asked.
func (r *router) find(ctx context.Context, a *app, wants []string) (*card, model, net.Conn, func(), error) {
	began, woke := time.Now(), false
	// When a card last was on its way, for one that changes its model meanwhile.
	hope := time.Time{}
	for quick := true; ; quick = false {
		// Read anew each time: the owner may change it while this waits.
		set := r.byHand()
		places, pinned := set.of(a)
		// Every machine at once; the loop below then reads the answers in order.
		for _, p := range places {
			go r.read(r.conf.Cards[p.Card], p.Card, true)
		}
		var whys []string
		var sleepers []*card
		// `awake` is the best of the cards that are, as far as it is worth waiting
		// for: not one that has been empty or stuck for long.
		best, awake, skipped := no, no, false
		for _, p := range places {
			c := r.conf.Cards[p.Card]
			if !pinned && slices.Contains(set.Reserved, p.Card) {
				whys = append(whys, c.Name+" is reserved")
				continue
			}
			s := r.read(c, p.Card, quick)
			now := s.now
			skipped = skipped || s.skipped
			st, why := judge(p, c, now, s.last, wants)
			if now == nil && st == no && s.missed == 1 && s.last != nil {
				// One answer that got lost says nothing about a card that was fine.
				if was, _ := judge(p, c, s.last, nil, wants); was >= soon {
					st, s.since = maybe, time.Now()
				}
			}
			if now == nil && st == no && !hope.IsZero() {
				st = maybe // one answer that got lost does not end a wait
			}
			// The status is a few seconds old at times. A server that answers
			// has loaded the model it was loading.
			if st == ready || (st == soon && now.Profile != "") {
				if !r.healthy(ctx, c) {
					st, why = soon, "does not answer yet"
				} else if release, err := lease(ctx, c); err != nil {
					st, why = soon, "is just going to sleep"
				} else if conn, err := dial(ctx, "tcp", strings.TrimPrefix(c.URL, "http://")); err != nil {
					release()
					st, why = soon, "does not answer any more"
				} else if !r.mayUse(a, p.Card) {
					// Set by hand while this was under way.
					conn.Close()
					release()
					st, why = soon, "was just set aside"
				} else {
					return c, c.Models[now.Profile], conn, release, nil
				}
			}
			whys = append(whys, c.Name+" "+why)
			best = max(best, st)
			hopeful := time.Since(s.since) < r.pass
			if st == soon && now.Mode == "loading" {
				hopeful = time.Since(s.since) < r.slow
			} else if st == soon {
				hopeful = time.Since(began) < r.pass
			}
			if st == asleep {
				sleepers = append(sleepers, c)
			} else if hopeful {
				awake = max(awake, st)
			}
		}
		if err := ctx.Err(); err != nil {
			return nil, model{}, nil, nil, err
		}
		if skipped {
			continue // now with their answers
		}
		// ⛔ ONLY WHEN NO OTHER CARD WILL DO. A machine that the owner put to sleep
		// stays awake once it is woken.
		if awake == no {
			for _, c := range sleepers {
				r.wakeUp(c)
				woke = true
			}
		}
		over := time.Since(began) >= r.wait || best == no
		if best > maybe {
			hope = time.Now()
		} else if !woke {
			since := began
			if hope.After(began) {
				since = hope
			}
			over = over || time.Since(since) >= r.pass
		}
		if over {
			text := "no card can take this for %s now: %s"
			if pinned {
				text = "%s is set to use one card only: %s"
			}
			return nil, model{}, nil, nil, fmt.Errorf(text, a.Title, reasons(whys))
		}
		select {
		case <-ctx.Done():
		case <-time.After(r.poll):
		}
	}
}

// wakeUp sends one magic packet per machine and spell, however many ask.
func (r *router) wakeUp(c *card) {
	r.mu.Lock()
	due := time.Since(r.woken[c.MAC]) > rewake
	if due {
		r.woken[c.MAC] = time.Now()
	}
	r.mu.Unlock()
	if !due {
		return
	}
	hw, err := net.ParseMAC(c.MAC)
	if err == nil {
		var conn net.Conn
		if conn, err = net.Dial("udp", c.Broadcast); err == nil {
			_, err = conn.Write(append(bytes.Repeat([]byte{0xff}, 6), bytes.Repeat(hw, 16)...))
			conn.Close()
		}
	}
	log.Printf("waking %s: %v", c.Name, err)
}

// lease keeps a machine that can sleep awake for one request. Its own logind
// puts this in line with a suspend, so a refusal means that one won. Nothing has
// been sent yet, so waiting for it and waking the machine again is safe.
//
// ⚠️ NO LEASE SERVICE IS NOT A REFUSAL. Then this goes on without one, as it
// would on a machine that never sleeps.
func lease(ctx context.Context, c *card) (func(), error) {
	if c.Lease == "" {
		return func() {}, nil
	}
	call := func(ctx context.Context, method, path string) (*http.Response, error) {
		req, err := http.NewRequestWithContext(ctx, method, c.Lease+path, nil)
		if err != nil {
			return nil, err
		}
		return ask.Do(req)
	}
	// Not ended by an app that hangs up: the lease would be given all the same, and
	// nobody would know it to give it back.
	quick, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
	defer cancel()
	resp, err := call(quick, "POST", "/lease")
	if err != nil {
		log.Printf("%s: no lease: %v", c.Name, err)
		return func() {}, nil
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusConflict {
		return nil, errors.New("suspending")
	}
	var got struct {
		ID string `json:"id"`
	}
	if resp.StatusCode != http.StatusCreated || json.NewDecoder(resp.Body).Decode(&got) != nil || got.ID == "" {
		log.Printf("%s: no lease: %s", c.Name, resp.Status)
		return func() {}, nil
	}
	path, stop := "/lease/"+url.PathEscape(got.ID), make(chan struct{})
	quietly := func(method, path string) {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if resp, err := call(ctx, method, path); err == nil {
			resp.Body.Close()
		}
	}
	go func() {
		t := time.NewTicker(45 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-stop:
				quietly("DELETE", path)
				return
			case <-t.C:
				quietly("POST", path+"/renew")
			}
		}
	}()
	return sync.OnceFunc(func() { close(stop) }), nil
}

// fail answers in the shape OpenAI's clients read. They repeat a 5xx by
// themselves, and only some of them heed the header that says whether to. So a
// 5xx from here always means that nothing was sent to a model.
func fail(w http.ResponseWriter, code int, again bool, text string) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("X-Should-Retry", fmt.Sprint(again))
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]any{"error": map[string]any{"message": text, "type": "gpu_router", "code": code}})
}

var errMemory = errors.New("too much is being sent at once")

// body reads a request whole: it has to outlive the wait for a card, and its
// model name has to be known before it can be sent anywhere.
func (r *router) body(w http.ResponseWriter, q *http.Request) ([]byte, func(), error) {
	var mine int64
	free := func() { r.held.Add(-mine); mine = 0 }
	take := func(n int64) error {
		mine += n
		if r.held.Add(n) > maxHeld {
			return errMemory
		}
		return nil
	}
	in := http.MaxBytesReader(w, q.Body, maxBody)
	size := q.ContentLength
	if size > maxBody {
		return nil, free, &http.MaxBytesError{Limit: maxBody}
	}
	if size >= 0 {
		if err := take(size); err != nil {
			return nil, free, err
		}
		b := make([]byte, size)
		_, err := io.ReadFull(in, b)
		return b, free, err
	}
	var buf bytes.Buffer
	for {
		if err := take(1 << 20); err != nil {
			return nil, free, err
		}
		if n, err := io.CopyN(&buf, in, 1<<20); err == io.EOF {
			return buf.Bytes(), free, nil
		} else if err != nil {
			return nil, free, fmt.Errorf("after %d bytes: %w", n, err)
		}
	}
}

func (r *router) serve(w http.ResponseWriter, q *http.Request, name, path string) {
	http.NewResponseController(w).SetReadDeadline(time.Now().Add(5 * time.Minute))
	b, free, err := r.body(w, q)
	defer free()
	var big *http.MaxBytesError
	switch {
	case errors.As(err, &big):
		fail(w, http.StatusRequestEntityTooLarge, false, fmt.Sprintf("the request is larger than %d MB", maxBody>>20))
		return
	case errors.Is(err, errMemory):
		fail(w, http.StatusServiceUnavailable, true, err.Error())
		return
	case err != nil:
		fail(w, http.StatusBadRequest, false, "the request could not be read")
		return
	}
	http.NewResponseController(w).SetReadDeadline(time.Time{})
	s, err := scan(b)
	if err != nil {
		fail(w, http.StatusBadRequest, false, err.Error())
		return
	}
	if name == "" {
		name = s.model
	}
	a := r.apps[name]
	// "coding:qwen4-35b-a3b-fast" is that app with that model and no other.
	if id, one, more := strings.Cut(name, ":"); a == nil && more && r.apps[id] != nil {
		a = r.apps[id].only(one)
	}
	if a == nil {
		fail(w, http.StatusNotFound, false, fmt.Sprintf("there is no app or model called %q; GET /v1/models lists them", name))
		return
	}
	if !possible(a, r.conf.Cards, s.wants) {
		fail(w, http.StatusBadRequest, false, fmt.Sprintf("no model for %s can take %s", a.Title, strings.Join(s.wants, " and ")))
		return
	}

	began := time.Now()
	c, m, conn, release, err := r.find(q.Context(), a, s.wants)
	if err != nil {
		if q.Context().Err() == nil {
			log.Printf("%s: %v", a.ID, err)
			r.usage.request(a.ID, "", tally{Failed: 1})
			fail(w, http.StatusServiceUnavailable, true, err.Error())
		}
		return
	}
	defer release()
	defer conn.Close()
	if d := time.Since(began); d > 5*time.Second {
		log.Printf("%s: waited %s for %s", a.ID, d.Round(time.Second), c.Name)
	}
	r.mu.Lock()
	u := r.use[a.ID]
	if u.On != c.Name {
		log.Printf("%s: now on %s, %s", a.ID, c.Name, m.Label)
	}
	u.Active, u.Last, u.On = u.Active+1, time.Now().Unix(), c.Name
	r.mu.Unlock()
	defer func() {
		r.mu.Lock()
		u.Active--
		r.mu.Unlock()
	}()

	count := func(t tally) { r.usage.request(a.ID, c.id, t) }

	// The card's own name for its model goes where the app's was.
	served, _ := json.Marshal(m.Served)
	parts := []io.Reader{bytes.NewReader(b[:s.start]), bytes.NewReader(served), bytes.NewReader(b[s.end:])}
	length := len(b) - (s.end - s.start) + len(served)
	if s.end == 0 {
		field := append(append([]byte(`"model":`), served...), ',')
		if s.empty {
			field = field[:len(field)-1]
		}
		parts = []io.Reader{bytes.NewReader(b[:s.open]), bytes.NewReader(field), bytes.NewReader(b[s.open:])}
		length = len(b) + len(field)
	}
	to, _ := url.Parse(c.URL)
	(&httputil.ReverseProxy{
		Transport:     over(conn),
		FlushInterval: -1, // word by word, as the model writes
		Rewrite: func(p *httputil.ProxyRequest) {
			p.Out.URL = &url.URL{Scheme: to.Scheme, Host: to.Host, Path: path}
			p.Out.Host = to.Host
			p.Out.Body, p.Out.GetBody = io.NopCloser(io.MultiReader(parts...)), nil
			p.Out.ContentLength = int64(length)
			// Keys are for this address, not for what is behind it. The last two
			// would let Go send a POST twice.
			for _, h := range []string{"Authorization", "X-Api-Key", "Cookie", "Expect", "Idempotency-Key", "X-Idempotency-Key"} {
				p.Out.Header.Del(h)
			}
			// Who asks, which tailscaled adds to what comes over HTTPS.
			for h := range p.Out.Header {
				if strings.HasPrefix(h, "Tailscale-") {
					delete(p.Out.Header, h)
				}
			}
		},
		ModifyResponse: func(p *http.Response) error {
			p.Header.Set("X-Gpu-Card", c.Name)
			p.Header.Set("X-Gpu-Model", m.Label)
			// Its own error stays as it is: whole, and with nothing in it to act on.
			if p.StatusCode >= 500 {
				p.Header.Set("X-Should-Retry", "false")
			}
			p.Body = &meter{ReadCloser: p.Body, stream: streams(p), done: func(t tally, broken bool) {
				// An app that hangs up breaks it off too, and that is no failure.
				if p.StatusCode >= 500 || broken && q.Context().Err() == nil {
					t.Failed = 1
				}
				count(t)
			}}
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, q *http.Request, err error) {
			if q.Context().Err() != nil {
				count(tally{})
				return
			}
			count(tally{Failed: 1})
			log.Printf("%s: %s stopped: %v", a.ID, c.Name, err)
			fail(w, http.StatusFailedDependency, false, c.Name+" stopped while answering. It may have acted on the request already")
		},
	}).ServeHTTP(w, q)
}

// describe is an app as a model in OpenAI's list, with the fields clients look
// for. It promises what holds on every card the app can land on.
func (r *router) describe(a *app) map[string]any {
	context, can := common(a, r.conf.Cards)
	in := []string{"text"}
	for _, x := range [][2]string{{"images", "image"}, {"video", "video"}} {
		if slices.Contains(can, x[0]) {
			in = append(in, x[1])
		}
	}
	return map[string]any{
		"id": a.ID, "object": "model", "created": 0, "owned_by": "gpu-router", "name": a.Title,
		"max_model_len": context, "context_length": context, "input_modalities": in,
		"modalities": map[string]bool{"vision": slices.Contains(can, "images"), "video": slices.Contains(can, "video")},
	}
}

// now is where each app would land, from what the cards say. It asks no model
// server, so a menu can read it every minute.
func (r *router) now() []map[string]any {
	set, out := r.byHand(), []map[string]any{}
	var wg sync.WaitGroup
	for id, c := range r.conf.Cards {
		wg.Go(func() { r.read(c, id, false) })
	}
	wg.Wait()
	for _, a := range r.conf.Apps {
		if !a.Listed {
			continue
		}
		e := map[string]any{"id": a.ID, "title": a.Title, "state": "none"}
		places, pinned := set.of(a)
		if pinned {
			e["pin"] = set.Pins[a.ID]
		}
		var whys []string
		best := no
		for _, p := range places {
			c := r.conf.Cards[p.Card]
			if !pinned && slices.Contains(set.Reserved, p.Card) {
				whys = append(whys, c.Name+" is reserved")
				continue
			}
			seen := r.read(c, p.Card, false)
			s := seen.now
			st, why := judge(p, c, s, seen.last, nil)
			if st > max(best, maybe) {
				best = st
				e["state"] = map[state]string{maybe: "none", asleep: "asleep", soon: "loading", ready: "ready"}[st]
				e["card"] = p.Card
				delete(e, "model")
				if s != nil {
					e["model"] = s.Profile
				}
			}
			if st == ready {
				break
			}
			whys = append(whys, c.Name+" "+why)
		}
		if best != ready {
			e["why"] = reasons(whys)
		}
		r.mu.Lock()
		e["use"] = *r.use[a.ID]
		r.mu.Unlock()
		out = append(out, e)
	}
	return out
}

func (r *router) byHand() byHand {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.set
}

// mayUse says whether an app may use a card at this moment.
func (r *router) mayUse(a *app, card string) bool {
	set := r.byHand()
	places, pinned := set.of(a)
	return slices.ContainsFunc(places, func(p place) bool { return p.Card == card }) && (pinned || !slices.Contains(set.Reserved, card))
}

// load takes up what was set before a restart. An app or card that is gone since
// takes its line with it.
func (r *router) load(file string) {
	var old byHand
	raw, err := os.ReadFile(file)
	if err == nil {
		err = json.Unmarshal(raw, &old)
	}
	if err != nil && !os.IsNotExist(err) {
		log.Printf("what was set by hand is lost: %v", err)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.file = file
	for id, card := range old.Pins {
		if a := r.apps[id]; a != nil && a.Listed {
			if next, err := r.set.pin(a, card); err == nil {
				r.set = next
			}
		}
	}
	for _, card := range old.Reserved {
		if r.conf.Cards[card] != nil {
			r.set = r.set.reserve(card, true)
		}
	}
}

// change sets one thing by hand: PUT /pin/<app>?card=<card>, with no card for
// the usual order, or PUT /reserve/<card>?on=true|false.
func (r *router) change(w http.ResponseWriter, q *http.Request) {
	// A web page can send this from a browser on the tailnet. They all say so.
	if q.Header.Get("Origin") != "" {
		fail(w, http.StatusForbidden, false, "not from a web page")
		return
	}
	what, id, _ := strings.Cut(strings.TrimPrefix(q.URL.Path, "/"), "/")
	r.mu.Lock()
	defer r.mu.Unlock()
	next, err := r.set, error(nil)
	switch on := q.URL.Query().Get("on"); {
	case what == "pin" && r.apps[id] != nil && r.apps[id].Listed && q.URL.Query().Has("card"):
		next, err = next.pin(r.apps[id], q.URL.Query().Get("card"))
	case what == "reserve" && r.conf.Cards[id] != nil && (on == "true" || on == "false"):
		next = next.reserve(id, on == "true")
	default:
		err = errors.New("there is no such app, card or setting")
	}
	if err != nil {
		fail(w, http.StatusBadRequest, false, err.Error())
		return
	}
	if r.file != "" {
		raw, _ := json.Marshal(next)
		if err = os.WriteFile(r.file+".new", raw, 0o600); err == nil {
			err = os.Rename(r.file+".new", r.file)
		}
		if err != nil {
			log.Printf("could not keep what was set: %v", err)
			fail(w, http.StatusInternalServerError, false, "could not be kept, so nothing changed")
			return
		}
	}
	r.set = next
	log.Printf("set by hand: pins %v, reserved %v", next.Pins, next.Reserved)
	answer(w, next)
}

func answer(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

// tailnets are the addresses Tailscale gives to machines.
var tailnets = []netip.Prefix{netip.MustParsePrefix("100.64.0.0/10"), netip.MustParsePrefix("fd7a:115c:a1e0::/48")}

// outside says that tailscaled, which does the HTTPS on this machine, passed on
// a request from something that is not on the tailnet: a pod here. Asked
// directly, the service's own rules refuse it, and this must not be a way round.
func outside(q *http.Request) bool {
	from, err := netip.ParseAddrPort(q.RemoteAddr)
	said := q.Header.Values("X-Forwarded-For")
	if err != nil || !from.Addr().Unmap().IsLoopback() || len(said) == 0 {
		return false
	}
	who, err := netip.ParseAddr(said[0])
	return err != nil || len(said) > 1 || !slices.ContainsFunc(tailnets, func(p netip.Prefix) bool { return p.Contains(who.Unmap()) })
}

// handler serves one listener. An app is named by the listener, by the first
// part of the path (/home/v1/…) or by the model in the request, in that order.
func (r *router) handler(fixed string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if outside(q) {
			fail(w, http.StatusForbidden, false, "only for machines on the tailnet")
			return
		}
		name, path := fixed, q.URL.Path
		if name == "" {
			first, rest, more := strings.Cut(strings.TrimPrefix(path, "/"), "/")
			if more && r.apps[first] != nil {
				name, path = first, "/"+rest
			}
		}
		switch {
		case q.Method == "GET" && path == "/v1/models":
			list := []any{}
			for _, a := range r.conf.Apps {
				if name == "" || a.ID == name {
					list = append(list, r.describe(a))
				}
			}
			answer(w, map[string]any{"object": "list", "data": list})
		case q.Method == "GET" && path == "/apps" && name == "":
			answer(w, map[string]any{"apps": r.now(), "reserved": append([]string{}, r.byHand().Reserved...)})
		case q.Method == "GET" && path == "/usage" && name == "":
			answer(w, r.usage.report(r.titles))
		case q.Method == "PUT" && name == "":
			r.change(w, q)
		// This address answers, whatever the cards do.
		case q.Method == "GET" && path == "/health":
			answer(w, map[string]string{"status": "ok"})
		case q.Method == "POST" && slices.Contains(paths, path):
			r.serve(w, q, name, path)
		default:
			fail(w, http.StatusNotFound, false, "nothing answers "+q.Method+" on this path")
		}
	})
}

func main() {
	file := flag.String("config", "", "cards and apps, as JSON")
	kept := flag.String("state", "", "the folder for what is set by hand, and the usage")
	flag.Parse()
	var c config
	raw, err := os.ReadFile(*file)
	if err == nil {
		err = json.Unmarshal(raw, &c)
	}
	var r *router
	if err == nil {
		r, err = newRouter(c)
	}
	if err != nil {
		log.Fatalf("config: %v", err)
	}
	if *kept != "" {
		r.load(*kept + "/by-hand.json")
		r.usage.load(*kept + "/usage.json")
	}
	go r.watch()
	// ⚠️ NO SLOW STOP. Waiting for answers here would leave Home Assistant without
	// an address meanwhile, and the longest ones would still be cut.
	failed := make(chan error)
	for _, l := range c.Listen {
		srv := &http.Server{Addr: l.Addr, Handler: r.handler(l.App), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 2 * time.Minute}
		go func() { failed <- srv.ListenAndServe() }()
		log.Printf("on %s %s", l.Addr, l.App)
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, os.Interrupt)
	select {
	case err := <-failed:
		log.Fatal(err)
	case <-stop:
		r.usage.save()
	}
}
