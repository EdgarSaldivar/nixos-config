// gpu-seatd: what each GPU on this host is doing, as read-only JSON.
//
// The Amon Dîn menu polls this once a minute on every GPU host. It answers one
// question per card: is it serving a model, training, gaming, in use by
// something else, or free?
//
// ⛔ READ ONLY. There is no endpoint that changes anything, and there must not
// be one: the port is open to the tailnet without a login. Changes go over SSH.
//
// ⛔ NAMES, NEVER COMMAND LINES. A job's command line can carry a token or a
// private path. Only a container's name, a script's file name or a program name
// ever leaves the host.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// Below this a card counts as empty: a desktop compositor or an idle game
// launcher keeps a few hundred MiB without using the card.
const busyMiB = 1536

type seatConfig struct {
	ID    string   `json:"id"`
	Card  string   `json:"card"`
	UUID  string   `json:"uuid"`
	Locks []string `json:"locks"`
	// All optional: a card nothing manages yet has none of them.
	InferenceUnit string `json:"inferenceUnit"`
	HealthURL     string `json:"healthUrl"`
	Profile       string `json:"profile"`     // fixed profile
	ServingFile   string `json:"servingFile"` // or where the launcher records it
	GamingUnit    string `json:"gamingUnit"`
	ChoiceFile    string `json:"choiceFile"` // what it is set to; beside it .before and .until
	TrainFile     string `json:"trainFile"` // the run that has the card, while one does
	TrainDir      string `json:"trainDir"`  // the queue: queue/<number>-<name>, done, failed, and paused
	RunsDir       string `json:"runsDir"`   // folders with a run.sh, offered to start
}

type config struct {
	Host       string       `json:"host"`
	DockerRoot string       `json:"dockerRoot"`
	History    string       `json:"historyFile"`
	Seats      []seatConfig `json:"seats"`
}

type seatStatus struct {
	ID   string `json:"id"`
	Card string `json:"card"`
	// serving, loading, training, job, gaming, other, failed, free or unknown.
	Mode     string   `json:"mode"`
	Name     string   `json:"name,omitempty"`    // job or container
	Profile  string   `json:"profile,omitempty"` // served profile
	Percent  *float64 `json:"percent,omitempty"` // of the training run
	LeftS    *float64 `json:"left_s,omitempty"`
	Managed  bool     `json:"managed,omitempty"`    // the training queue's own run, so it can be paused
	Waiting  int      `json:"waiting,omitempty"`    // runs behind the current one
	Paused   string   `json:"paused,omitempty"`     // the run a pause holds
	PausedBy string   `json:"paused_why,omitempty"` // when the queue paused it by itself
	Loading  bool     `json:"loading,omitempty"`    // a finished run is being loaded to try
	Try      []string `json:"try,omitempty"`        // finished runs that can be tried
	Ready    []string `json:"ready,omitempty"`      // runs that can be started here
	Failed   []string `json:"failed,omitempty"`     // those of them that failed last time
	CanKeep  bool     `json:"can_keep,omitempty"`   // its choice can be given an end
	Before   string   `json:"before,omitempty"`     // what the choice replaced
	Until    int64    `json:"until,omitempty"`      // when the choice ends, in Unix seconds
	Back     string   `json:"back,omitempty"`       // and what comes back then
	UsedMiB  *float64 `json:"used_mib,omitempty"`
	TotalMiB *float64 `json:"total_mib,omitempty"`
	TempC    *float64 `json:"temp_c,omitempty"`
	Watts    *float64 `json:"watts,omitempty"`
	LimitW   *float64 `json:"limit_w,omitempty"`
	Util     *float64 `json:"util,omitempty"`
}

type gpu struct{ used, total, temp, watts, limit, util *float64 }

type process struct {
	uuid string
	pid  int
	mib  float64
}

// host is everything read from the machine, so tests can stand in for it.
type host struct {
	smi       func(args ...string) (string, error)
	unitState func(unit string) string
	healthy   func(url string) bool
	readFile  func(path string) ([]byte, error)
	lockID    func(path string) (string, error) // "maj:min:inode" as /proc/locks prints it
	list      func(dir string) []string         // file names, sorted
	canRun    func(path string) bool            // an executable file
}

func number(s string) *float64 {
	v, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil {
		return nil // "[N/A]": say nothing rather than zero
	}
	return &v
}

func readGPUs(h host) (map[string]gpu, error) {
	out, err := h.smi("--query-gpu=uuid,memory.used,memory.total,temperature.gpu,power.draw,enforced.power.limit,utilization.gpu", "--format=csv,noheader,nounits")
	if err != nil {
		return nil, err
	}
	gpus := map[string]gpu{}
	for _, line := range strings.Split(out, "\n") {
		f := strings.Split(line, ",")
		if len(f) == 7 {
			gpus[strings.TrimSpace(f[0])] = gpu{number(f[1]), number(f[2]), number(f[3]), number(f[4]), number(f[5]), number(f[6])}
		}
	}
	return gpus, nil
}

func readProcesses(h host) []process {
	out, err := h.smi("--query-compute-apps=gpu_uuid,pid,used_memory", "--format=csv,noheader,nounits")
	if err != nil {
		return nil
	}
	var ps []process
	for _, line := range strings.Split(out, "\n") {
		f := strings.Split(line, ",")
		if len(f) != 3 {
			continue
		}
		pid, err := strconv.Atoi(strings.TrimSpace(f[1]))
		if err != nil {
			continue
		}
		p := process{uuid: strings.TrimSpace(f[0]), pid: pid}
		if m := number(f[2]); m != nil {
			p.mib = *m
		}
		ps = append(ps, p)
	}
	return ps
}

// lockHolders maps "maj:min:inode" to the PID that holds it. A waiter's line
// has "->" after its number and is not a holder.
func lockHolders(h host) map[string]int {
	holders := map[string]int{}
	payload, err := h.readFile("/proc/locks")
	if err != nil {
		return holders
	}
	for _, line := range strings.Split(string(payload), "\n") {
		f := strings.Fields(line)
		if len(f) < 6 || f[1] == "->" {
			continue
		}
		pid, _ := strconv.Atoi(f[4])
		holders[f[5]] = pid
	}
	return holders
}

var (
	containerID = regexp.MustCompile(`docker-([0-9a-f]{64})\.scope`)
	trains      = regexp.MustCompile(`(?i)(^|[^a-z])(train|training|trainer|finetune|fine-tune|qlora|sft)([^a-z]|$)`)
	safeName    = regexp.MustCompile(`[^A-Za-z0-9._-]`)
	runName     = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,47}$`) // what seatctl accepts
)

// describe names the program behind a PID and says whether it looks like
// training. The command line is looked at here and goes no further.
func describe(h host, root string, pid int) (name string, training bool) {
	if pid <= 0 {
		return "", false
	}
	proc := fmt.Sprintf("/proc/%d/", pid)
	raw, _ := h.readFile(proc + "cmdline")
	args := strings.Split(strings.TrimRight(string(raw), "\x00"), "\x00")
	for _, a := range args {
		base := filepath.Base(a)
		if strings.HasSuffix(base, ".py") || strings.HasSuffix(base, ".sh") {
			name = base
			break
		}
	}
	if cg, err := h.readFile(proc + "cgroup"); err == nil {
		if m := containerID.FindStringSubmatch(string(cg)); m != nil {
			var c struct{ Name string }
			if payload, err := h.readFile(filepath.Join(root, "containers", m[1], "config.v2.json")); err == nil && json.Unmarshal(payload, &c) == nil && c.Name != "" {
				training = trains.MatchString(name)
				name = strings.TrimPrefix(c.Name, "/")
			}
		}
	}
	if name == "" {
		comm, _ := h.readFile(proc + "comm")
		name = strings.TrimSpace(string(comm))
	}
	name = safeName.ReplaceAllString(name, "")
	if len(name) > 48 {
		name = name[:48]
	}
	return name, training || trains.MatchString(name)
}

func servedProfile(h host, s seatConfig) string {
	if s.ServingFile == "" {
		return s.Profile
	}
	payload, _ := h.readFile(s.ServingFile)
	for _, line := range strings.Split(string(payload), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSpace(line), "profile="); ok {
			return v
		}
	}
	return s.Profile
}

// queue reports the runs of a card's training queue, first to last, and whether
// a pause holds them. A pause the queue made by itself says why.
func queue(h host, s seatConfig) (names []string, paused bool, why string) {
	if s.TrainDir == "" {
		return nil, false, ""
	}
	for _, f := range h.list(filepath.Join(s.TrainDir, "queue")) {
		if _, name, ok := strings.Cut(f, "-"); ok {
			names = append(names, safeName.ReplaceAllString(name, ""))
		}
	}
	text, err := h.readFile(filepath.Join(s.TrainDir, "paused"))
	return names, err == nil && len(names) > 0, strings.TrimSpace(string(text))
}

// maxReady keeps the menu, and this answer, short.
const maxReady = 12

// tryable lists the runs in RunsDir whose result can be served: those with a
// try.sh that are not waiting to train.
func tryable(h host, s seatConfig, queued []string) (names []string) {
	if s.RunsDir == "" {
		return nil
	}
	for _, name := range h.list(s.RunsDir) {
		if len(names) < maxReady && runName.MatchString(name) && !slices.Contains(queued, name) && h.canRun(filepath.Join(s.RunsDir, name, "try.sh")) {
			names = append(names, name)
		}
	}
	return names
}

// ready lists the runs in RunsDir that are neither queued nor finished, and
// which of those failed. A folder seatctl would refuse is not offered.
func ready(h host, s seatConfig) (names, failed []string) {
	if s.RunsDir == "" || s.TrainDir == "" {
		return nil, nil
	}
	in := func(state string) map[string]bool {
		found := map[string]bool{}
		for _, f := range h.list(filepath.Join(s.TrainDir, state)) {
			if _, name, ok := strings.Cut(f, "-"); ok {
				found[name] = true
			}
		}
		return found
	}
	queued, done, broke := in("queue"), in("done"), in("failed")
	for _, name := range h.list(s.RunsDir) {
		if len(names) == maxReady {
			break
		}
		if queued[name] || done[name] || !runName.MatchString(name) || !h.canRun(filepath.Join(s.RunsDir, name, "run.sh")) {
			continue
		}
		names = append(names, name)
		if broke[name] {
			failed = append(failed, name)
		}
	}
	return names, failed
}

// currentRun reads what the training queue says it is doing, as key=value lines.
func currentRun(h host, s seatConfig) map[string]string {
	if s.TrainFile == "" {
		return nil
	}
	payload, err := h.readFile(s.TrainFile)
	if err != nil {
		return nil
	}
	run := map[string]string{}
	for _, line := range strings.Split(string(payload), "\n") {
		if k, v, ok := strings.Cut(line, "="); ok {
			run[k] = v
		}
	}
	return run
}

func running(state string) bool {
	return state == "active" || state == "activating" || state == "reloading"
}

func seat(h host, root string, s seatConfig, g gpu, present bool, procs []process, holders map[string]int) seatStatus {
	st := seatStatus{ID: s.ID, Card: s.Card, UsedMiB: g.used, TotalMiB: g.total, TempC: g.temp, Watts: g.watts, LimitW: g.limit, Util: g.util}

	// The program using the most memory on this card is the one worth naming.
	var top process
	for _, p := range procs {
		if p.uuid == s.UUID && p.mib >= top.mib {
			top = p
		}
	}

	// Said in every mode: a game leaves an interrupted run at the front.
	names, paused, why := queue(h, s)
	if paused {
		st.Paused, st.PausedBy = names[0], why
	} else {
		st.Waiting = len(names)
	}
	st.Ready, st.Failed = ready(h, s)
	st.Try = tryable(h, s, names)

	if s.ChoiceFile != "" {
		st.CanKeep = true
		before, _ := h.readFile(s.ChoiceFile + ".before")
		st.Before = safeName.ReplaceAllString(strings.TrimSpace(string(before)), "")
		until, _ := h.readFile(s.ChoiceFile + ".until")
		if f := strings.Fields(string(until)); len(f) == 2 {
			st.Until, _ = strconv.ParseInt(f[0], 10, 64)
			st.Back = safeName.ReplaceAllString(f[1], "")
		}
	}

	// A game wins over everything, as it does on the host itself.
	if s.GamingUnit != "" {
		if state := h.unitState(s.GamingUnit); running(state) || state == "deactivating" {
			st.Mode = "gaming"
			return st
		}
	}

	// Our own queue says more about its run than the lock and the process do.
	// While it waits for someone else's job, that job is what has the card.
	if run := currentRun(h, s); run != nil && run["state"] != "waiting" {
		st.Mode, st.Name = "training", safeName.ReplaceAllString(run["name"], "")
		if state := run["state"]; state == "loading" || state == "trying" {
			// Its queue is behind it, whole.
			st.Mode, st.Loading = "trying", state == "loading"
			return st
		}
		st.Percent, st.LeftS = number(run["percent"]), number(run["left_s"])
		st.Managed, st.Waiting = true, max(len(names)-1, 0)
		return st
	}
	// A held lock means a job owns the card, even between its steps when no
	// process is on the GPU.
	for _, path := range s.Locks {
		id, err := h.lockID(path)
		if err != nil {
			continue
		}
		pid, held := holders[id]
		if !held {
			continue
		}
		name, training := describe(h, root, pid)
		if top.mib >= busyMiB {
			n, t := describe(h, root, top.pid)
			training = training || t
			if n != "" {
				name = n
			}
		}
		st.Mode, st.Name = "job", name
		if training {
			st.Mode = "training"
		}
		return st
	}

	if s.InferenceUnit != "" {
		switch state := h.unitState(s.InferenceUnit); {
		case running(state):
			st.Mode, st.Profile = "loading", servedProfile(h, s)
			if s.HealthURL != "" && h.healthy(s.HealthURL) {
				st.Mode = "serving"
			}
			return st
		case state == "failed":
			st.Mode, st.Profile = "failed", servedProfile(h, s)
			return st
		}
	}

	switch {
	case top.mib >= busyMiB:
		name, training := describe(h, root, top.pid)
		st.Mode, st.Name = "other", name
		if training {
			st.Mode = "training"
		}
	case !present:
		st.Mode = "unknown"
	case g.used != nil && *g.used >= busyMiB:
		st.Mode = "other"
	default:
		st.Mode = "free"
	}
	return st
}

// change is one line of a host's history: what was done to which card.
type change struct {
	At   int64  `json:"at"`
	Seat string `json:"seat"`
	What string `json:"what"`
	Name string `json:"name,omitempty"`
	OK   bool   `json:"ok"`
	By   string `json:"by"`
}

// maxChanges keeps the menu, and this answer, short.
const maxChanges = 12

// history returns the newest changes first. seatctl writes the file.
func history(h host, path string) []change {
	out := []change{}
	if path == "" {
		return out
	}
	payload, _ := h.readFile(path)
	lines := strings.Split(strings.TrimSpace(string(payload)), "\n")
	for i := len(lines) - 1; i >= 0 && len(out) < maxChanges; i-- {
		f := strings.Split(lines[i], "\t")
		at, err := strconv.ParseInt(f[0], 10, 64)
		if err != nil || len(f) != 6 {
			continue
		}
		for j := range f {
			f[j] = safeName.ReplaceAllString(f[j], "")
		}
		out = append(out, change{At: at, Seat: f[1], What: f[2], Name: f[3], OK: f[4] == "ok", By: f[5]})
	}
	return out
}

func snapshot(h host, c config) []seatStatus {
	gpus, err := readGPUs(h)
	if err != nil {
		log.Printf("nvidia-smi: %v", err)
	}
	procs, holders := readProcesses(h), lockHolders(h)
	out := make([]seatStatus, 0, len(c.Seats))
	for _, s := range c.Seats {
		g, present := gpus[s.UUID]
		out = append(out, seat(h, c.DockerRoot, s, g, present, procs, holders))
	}
	return out
}

// newHandler serves GET /seats. Readings are kept for a few seconds so several
// clients never mean several nvidia-smi runs.
func newHandler(h host, c config, keep time.Duration) http.Handler {
	var (
		mu    sync.Mutex
		taken time.Time
		body  []byte
	)
	mux := http.NewServeMux()
	mux.HandleFunc("/seats", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		mu.Lock()
		if body == nil || time.Since(taken) > keep {
			body, _ = json.Marshal(map[string]any{"host": c.Host, "seats": snapshot(h, c), "history": history(h, c.History)})
			taken = time.Now()
		}
		payload := body
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		w.Write(payload)
	})
	return mux
}

func realHost(smi string) host {
	run := func(name string, args ...string) (string, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, name, args...).Output()
		return string(out), err
	}
	client := &http.Client{Timeout: time.Second}
	return host{
		smi: func(args ...string) (string, error) { return run(smi, args...) },
		unitState: func(unit string) string {
			out, err := run("systemctl", "show", "--property=ActiveState", "--value", unit)
			if err != nil {
				return "unknown"
			}
			return strings.TrimSpace(out)
		},
		healthy: func(url string) bool {
			resp, err := client.Get(url)
			if err != nil {
				return false
			}
			resp.Body.Close()
			return resp.StatusCode == http.StatusOK
		},
		readFile: os.ReadFile,
		list: func(dir string) []string {
			entries, _ := os.ReadDir(dir) // sorted by name, which starts with the time
			names := make([]string, 0, len(entries))
			for _, e := range entries {
				names = append(names, e.Name())
			}
			return names
		},
		canRun: func(path string) bool {
			st, err := os.Stat(path)
			return err == nil && st.Mode().IsRegular() && st.Mode()&0o111 != 0
		},
		lockID: func(path string) (string, error) {
			var st syscall.Stat_t
			if err := syscall.Stat(path, &st); err != nil {
				return "", err
			}
			return lockKey(uint64(st.Dev), uint64(st.Ino)), nil
		},
	}
}

// lockKey writes a file's identity the way /proc/locks does.
func lockKey(dev, ino uint64) string {
	major := (dev>>8)&0xfff | (dev>>32)&^uint64(0xfff)
	minor := dev&0xff | (dev>>12)&^uint64(0xff)
	return fmt.Sprintf("%02x:%02x:%d", major, minor, ino)
}

func main() {
	listen := flag.String("listen", "127.0.0.1:8003", "address to serve on")
	path := flag.String("config", "", "this host's cards, as JSON")
	smi := flag.String("nvidia-smi", "nvidia-smi", "nvidia-smi to run")
	flag.Parse()

	payload, err := os.ReadFile(*path)
	if err != nil {
		log.Fatal(err)
	}
	var c config
	if err := json.Unmarshal(payload, &c); err != nil {
		log.Fatal(err)
	}
	server := &http.Server{Addr: *listen, Handler: newHandler(realHost(*smi), c, 5*time.Second), ReadHeaderTimeout: 5 * time.Second}
	log.Printf("gpu-seatd: %d card(s) on %s", len(c.Seats), *listen)
	log.Fatal(server.ListenAndServe())
}
