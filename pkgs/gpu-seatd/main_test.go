package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

const (
	cardA = "GPU-aaaa"
	cardB = "GPU-bbbb"
	cid   = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
)

type fake struct {
	gpus, apps string
	smiErr     error
	units      map[string]string
	healthy    bool
	files      map[string]string
	locks      map[string]string
	dirs       map[string][]string
}

func (f fake) host() host {
	return host{
		smi: func(args ...string) (string, error) {
			if f.smiErr != nil {
				return "", f.smiErr
			}
			if strings.HasPrefix(args[0], "--query-gpu") {
				return f.gpus, nil
			}
			return f.apps, nil
		},
		unitState: func(u string) string {
			if s, ok := f.units[u]; ok {
				return s
			}
			return "inactive"
		},
		healthy: func(string) bool { return f.healthy },
		readFile: func(p string) ([]byte, error) {
			if s, ok := f.files[p]; ok {
				return []byte(s), nil
			}
			return nil, os.ErrNotExist
		},
		list:   func(d string) []string { return f.dirs[d] },
		canRun: func(p string) bool { _, ok := f.files[p]; return ok },
		lockID: func(p string) (string, error) {
			if s, ok := f.locks[p]; ok {
				return s, nil
			}
			return "", os.ErrNotExist
		},
	}
}

func idle() fake {
	return fake{
		gpus:  cardA + ", 836, 24564, 38, 14.03, 320.00, 29\n" + cardB + ", 1, 12288, 59, [N/A], 130.00, 0\n",
		units: map[string]string{}, files: map[string]string{}, locks: map[string]string{},
	}
}

var testConfig = config{Host: "h", DockerRoot: "/d", Seats: []seatConfig{
	{ID: "a", Card: "A", UUID: cardA, Locks: []string{"/a.lock"}, InferenceUnit: "model.service", HealthURL: "http://x", ServingFile: "/serving", GamingUnit: "game.target", TrainFile: "/train", TrainDir: "/q", RunsDir: "/runs"},
	{ID: "b", Card: "B", UUID: cardB},
}}

func first(f fake) seatStatus { return snapshot(f.host(), testConfig)[0] }

func TestIdleCardIsFreeDespiteALauncher(t *testing.T) {
	f := idle()
	f.apps = cardA + ", 7, 412\n"
	seats := snapshot(f.host(), testConfig)
	if seats[0].Mode != "free" || *seats[0].UsedMiB != 836 {
		t.Fatalf("seat a = %+v", seats[0])
	}
	if seats[1].Mode != "free" || seats[1].Watts != nil {
		t.Fatalf("an unreadable figure must be left out: %+v", seats[1])
	}
}

func TestServingLoadingAndFailed(t *testing.T) {
	f := idle()
	f.units["model.service"] = "active"
	f.files["/serving"] = "profile=some-model\nengine=ninfer\n"
	if s := first(f); s.Mode != "loading" || s.Profile != "some-model" {
		t.Fatalf("not healthy yet: %+v", s)
	}
	f.healthy = true
	if s := first(f); s.Mode != "serving" {
		t.Fatalf("healthy: %+v", s)
	}
	f.units["model.service"] = "failed"
	if s := first(f); s.Mode != "failed" {
		t.Fatalf("failed unit: %+v", s)
	}
}

func TestGamingWins(t *testing.T) {
	f := idle()
	f.units["game.target"], f.units["model.service"], f.healthy = "active", "active", true
	f.locks["/a.lock"] = "fe:00:1"
	f.files["/proc/locks"] = "1: FLOCK  ADVISORY  WRITE 9 fe:00:1 0 EOF\n"
	if s := first(f); s.Mode != "gaming" {
		t.Fatalf("%+v", s)
	}
}

func TestHeldLockNamesTheJobInItsContainer(t *testing.T) {
	f := idle()
	f.locks["/a.lock"] = "fe:00:1"
	f.files["/proc/locks"] = "1: FLOCK  ADVISORY  WRITE 9 fe:00:1 0 EOF\n1: -> FLOCK  ADVISORY  WRITE 10 fe:00:1 0 EOF\n"
	f.files["/proc/9/cmdline"] = "bash\x00/home/x/run.sh\x00--token\x00hunter2\x00"
	if s := first(f); s.Mode != "job" || s.Name != "run.sh" {
		t.Fatalf("between steps: %+v", s)
	}

	f.apps = cardA + ", 20, 21000\n"
	f.files["/proc/20/cgroup"] = "0::/system.slice/docker-" + cid + ".scope\n"
	f.files["/proc/20/cmdline"] = "python3\x00/work/ft_train.py\x00--key\x00hunter2\x00"
	f.files["/d/containers/"+cid+"/config.v2.json"] = `{"Name":"/ds-notes","Config":{"Env":["SECRET=hunter2"]}}`
	s := first(f)
	if s.Mode != "training" || s.Name != "ds-notes" {
		t.Fatalf("training: %+v", s)
	}
	if out, _ := json.Marshal(s); strings.Contains(string(out), "hunter2") {
		t.Fatalf("leaked an argument: %s", out)
	}
}

func TestTheTrainingQueue(t *testing.T) {
	f := idle()
	f.locks["/a.lock"] = "fe:00:1"
	f.files["/proc/locks"] = "1: FLOCK  ADVISORY  WRITE 9 fe:00:1 0 EOF\n"
	f.files["/proc/9/cmdline"] = "bash\x00/x/other-job.sh\x00"
	f.dirs = map[string][]string{"/q/queue": {"17-recaps-v2", "18-boards"}}

	// While the queue waits for someone else's job, that job has the card.
	f.files["/train"] = "name=recaps-v2\nstate=waiting\npercent=\nleft_s=\n"
	if s := first(f); s.Mode != "job" || s.Name != "other-job.sh" || s.Managed || s.Waiting != 2 {
		t.Fatalf("waiting: %+v", s)
	}
	f.units["game.target"] = "active"
	if s := first(f); s.Mode != "gaming" || s.Waiting != 2 {
		t.Fatalf("a game: %+v", s)
	}
	delete(f.units, "game.target")
	f.files["/train"] = "name=recaps-v2\nstate=training\npercent=62\nleft_s=900\n"
	if s := first(f); s.Mode != "training" || s.Name != "recaps-v2" || !s.Managed || s.Waiting != 1 || *s.Percent != 62 || *s.LeftS != 900 {
		t.Fatalf("training: %+v", s)
	}
	f.files["/train"] = "name=recaps-v2\nstate=training\npercent=\nleft_s=\n"
	if s := first(f); s.Percent != nil || s.LeftS != nil {
		t.Fatalf("no progress yet: %+v", s)
	}
	// Paused: the card is back with its model, and the run is still named.
	delete(f.files, "/train")
	delete(f.files, "/proc/locks")
	f.files["/q/paused"] = ""
	f.units["model.service"], f.healthy = "active", true
	if s := first(f); s.Mode != "serving" || s.Paused != "recaps-v2" || s.Waiting != 0 {
		t.Fatalf("paused: %+v", s)
	}
	f.files["/q/paused"] = "its memory was too hot\n"
	if s := first(f); s.Paused != "recaps-v2" || s.PausedBy != "its memory was too hot" {
		t.Fatalf("paused by itself: %+v", s)
	}
}

func TestRunsThatCanBeStarted(t *testing.T) {
	f := idle()
	f.dirs = map[string][]string{
		"/runs":     {"again", "bad name", "boards", "finished", "no-script", "recaps-v2"},
		"/q/queue":  {"17-boards"},
		"/q/done":   {"15-finished"},
		"/q/failed": {"16-again"},
	}
	for _, n := range []string{"again", "bad name", "boards", "finished", "recaps-v2"} {
		f.files["/runs/"+n+"/run.sh"] = ""
	}
	if s := first(f); strings.Join(s.Ready, " ") != "again recaps-v2" || strings.Join(s.Failed, " ") != "again" {
		t.Fatalf("%+v", s)
	}
	// Also during a game: the run then waits for it to end.
	f.units["game.target"] = "active"
	if s := first(f); s.Mode != "gaming" || len(s.Ready) != 2 {
		t.Fatalf("%+v", s)
	}
	if s := snapshot(f.host(), testConfig)[1]; s.Ready != nil {
		t.Fatalf("a card that does not train offered a run: %+v", s)
	}
}

func TestTryingAFinishedRun(t *testing.T) {
	f := idle()
	f.dirs = map[string][]string{
		"/runs":    {"bad name", "boards", "recaps-v2", "recaps-v3"},
		"/q/queue": {"17-boards"},
		"/q/done":  {"15-recaps-v2"},
	}
	for _, n := range []string{"bad name", "boards", "recaps-v2"} {
		f.files["/runs/"+n+"/try.sh"] = ""
	}
	if s := first(f); strings.Join(s.Try, " ") != "recaps-v2" {
		t.Fatalf("%+v", s)
	}
	f.files["/train"] = "name=recaps-v2\nstate=loading\npercent=\nleft_s=\n"
	if s := first(f); s.Mode != "trying" || !s.Loading || s.Name != "recaps-v2" || s.Managed || s.Waiting != 1 {
		t.Fatalf("loading: %+v", s)
	}
	f.files["/train"] = "name=recaps-v2\nstate=trying\npercent=\nleft_s=\n"
	if s := first(f); s.Mode != "trying" || s.Loading || s.Percent != nil {
		t.Fatalf("trying: %+v", s)
	}
}

func TestOnlyAnExecutableCanRun(t *testing.T) {
	dir := t.TempDir()
	for name, mode := range map[string]os.FileMode{"yes": 0o755, "no": 0o644} {
		if err := os.WriteFile(dir+"/"+name, nil, mode); err != nil {
			t.Fatal(err)
		}
	}
	can := realHost("").canRun
	if !can(dir+"/yes") || can(dir+"/no") || can(dir) || can(dir+"/gone") {
		t.Fatal("wrong")
	}
}

func TestAWaiterAloneIsNotAHolder(t *testing.T) {
	f := idle()
	f.locks["/a.lock"] = "fe:00:1"
	f.files["/proc/locks"] = "1: -> FLOCK  ADVISORY  WRITE 10 fe:00:1 0 EOF\n"
	if s := first(f); s.Mode != "free" {
		t.Fatalf("%+v", s)
	}
}

func TestSomethingElseOnTheCardIsNamed(t *testing.T) {
	f := idle()
	f.apps = cardA + ", 412, 412\n" + cardA + ", 20, 18948\n"
	f.files["/proc/20/cgroup"] = "0::/system.slice/docker-" + cid + ".scope\n"
	f.files["/d/containers/"+cid+"/config.v2.json"] = `{"Name":"/vlm-arm"}`
	if s := first(f); s.Mode != "other" || s.Name != "vlm-arm" {
		t.Fatalf("%+v", s)
	}
}

func TestTrainingIsAWordNotASubstring(t *testing.T) {
	for name, want := range map[string]bool{"ft_train.py": true, "pc-train-r3": true, "ds-qlora": true, "constraint.py": false, "restrained": false} {
		if trains.MatchString(name) != want {
			t.Errorf("%s: want %v", name, want)
		}
	}
}

func TestDriverFailureIsUnknownNotFree(t *testing.T) {
	f := idle()
	f.smiErr = errors.New("no driver")
	if s := first(f); s.Mode != "unknown" {
		t.Fatalf("%+v", s)
	}
}

func TestLockKeyMatchesProcLocks(t *testing.T) {
	// Real pairs, from stat and /proc/locks on two hosts.
	if k := lockKey(0xfe00, 18481747); k != "fe:00:18481747" {
		t.Fatal(k)
	}
	if k := lockKey(0x10302, 28595269); k != "103:02:28595269" {
		t.Fatal(k)
	}
}

func TestHTTPIsReadOnlyAndCached(t *testing.T) {
	f, calls := idle(), 0
	h := f.host()
	smi := h.smi
	h.smi = func(args ...string) (string, error) { calls++; return smi(args...) }
	server := httptest.NewServer(newHandler(h, testConfig, time.Minute))
	defer server.Close()

	for range 3 {
		resp, err := http.Get(server.URL + "/seats")
		if err != nil {
			t.Fatal(err)
		}
		var got struct {
			Host  string
			Seats []seatStatus
		}
		if err := json.NewDecoder(resp.Body).Decode(&got); err != nil || got.Host != "h" || len(got.Seats) != 2 {
			t.Fatalf("%+v %v", got, err)
		}
		resp.Body.Close()
	}
	if calls != 2 {
		t.Fatalf("nvidia-smi ran %d times for three requests", calls)
	}
	resp, _ := http.Post(server.URL+"/seats", "", nil)
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST = %d", resp.StatusCode)
	}
}

func TestTimedChoiceAndHistory(t *testing.T) {
	f := idle()
	c := testConfig
	c.Seats = append([]seatConfig{}, testConfig.Seats...)
	c.Seats[0].ChoiceFile, c.History = "/s/a", "/s/history"
	f.files["/s/a.before"] = "some-model\n"
	s := snapshot(f.host(), c)
	if !s[0].CanKeep || s[0].Before != "some-model" || s[0].Until != 0 || s[1].CanKeep {
		t.Fatalf("no end set: %+v", s)
	}
	f.files["/s/a.until"] = "1798000000 some-model\n"
	if s := snapshot(f.host(), c)[0]; s.Until != 1798000000 || s.Back != "some-model" {
		t.Fatalf("end set: %+v", s)
	}
	f.files["/s/a.until"] = "garbage"
	if s := snapshot(f.host(), c)[0]; s.Until != 0 || s.Back != "" {
		t.Fatalf("a broken file must say nothing: %+v", s)
	}

	lines := "junk\n"
	for i := range 20 {
		lines += fmt.Sprintf("%d\ta\tserve\tm%d|x\tok\tyou\n", 100+i, i)
	}
	f.files["/s/history"] = lines + "200\ta\tserve\tbad\tfailed\ttimer\n"
	h := history(f.host(), c.History)
	if len(h) != maxChanges || h[0] != (change{200, "a", "serve", "bad", false, "timer"}) || h[1].Name != "m19x" || !h[1].OK {
		t.Fatalf("history = %+v", h)
	}
	if h := history(f.host(), ""); h == nil || len(h) != 0 {
		t.Fatalf("a host without one must send an empty list: %v", h)
	}
}
