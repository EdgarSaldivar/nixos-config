package main

import (
	"bytes"
	"encoding/json"
	"errors"
)

// scanned is what routing needs from a request: where its model name is, and
// what the card must be able to do with it.
type scanned struct {
	model      string
	start, end int // the quoted model name in the body; both 0 without one
	open       int // just after the opening brace
	empty      bool
	wants      []string
}

var partTypes = map[string]string{
	"image_url": "images", "input_image": "images", "image": "images",
	"video_url": "video", "input_video": "video", "video": "video",
}

// scan walks the JSON once and copies none of it: a request can carry a clip of
// many megabytes, and this runs on a small machine.
func scan(b []byte) (scanned, error) {
	var s scanned
	i := bytes.IndexByte(b, '{')
	if !json.Valid(b) || i < 0 || len(bytes.TrimSpace(b[:i])) > 0 {
		return s, errors.New("the request must be a JSON object")
	}
	s.open, s.empty = i+1, true
	type level struct {
		object, key bool // key: a name comes next
		name        string
	}
	var in []level
	models := 0
	want := func(w string) {
		for _, x := range s.wants {
			if x == w {
				return
			}
		}
		s.wants = append(s.wants, w)
	}
	for ; i < len(b); i++ {
		switch b[i] {
		case '{', '[':
			// Something inside the list of tools: an empty one asks for nothing.
			if len(in) == 2 && (in[0].name == "tools" || in[0].name == "functions") {
				want("tools")
			}
			in = append(in, level{object: b[i] == '{', key: b[i] == '{'})
		case '}', ']':
			in = in[:len(in)-1]
		case ',':
			in[len(in)-1].key = in[len(in)-1].object
		case ':':
			in[len(in)-1].key = false
		case '"':
			end := stringEnd(b, i)
			top := &in[len(in)-1]
			switch {
			case top.key:
				s.empty = false
				// Only names this compares with are worth a copy.
				top.name = ""
				if end-i < 32 {
					top.name = string(b[i+1 : end])
				}
				if len(in) == 1 && top.name == "model" {
					models++
				}
				// A part may leave out its type.
				if len(in) > 1 && in[0].name == "messages" && (top.name == "image_url" || top.name == "video_url") {
					want(partTypes[top.name])
				}
			case len(in) == 1 && top.name == "model":
				if json.Unmarshal(b[i:end+1], &s.model) != nil {
					return s, errors.New("the model name cannot be read")
				}
				s.start, s.end = i, end+1
			case len(in) > 1 && top.name == "type" && (in[0].name == "messages" || in[0].name == "input") && end-i < 32:
				if w := partTypes[string(b[i+1:end])]; w != "" {
					want(w)
				}
			}
			i = end
		}
	}
	// Two names, or one that is not text, would be read one way here and another
	// way by the model server.
	if models > 1 || (models == 1 && s.end == 0) {
		return s, errors.New("the request must name one model, as text")
	}
	return s, nil
}

// stringEnd is the closing quote of the string that opens at i, in valid JSON.
func stringEnd(b []byte, i int) int {
	for j := i + 1; ; j++ {
		j += bytes.IndexByte(b[j:], '"')
		n := 0
		for k := j - 1; k > i && b[k] == '\\'; k-- {
			n++
		}
		if n%2 == 0 {
			return j
		}
	}
}
