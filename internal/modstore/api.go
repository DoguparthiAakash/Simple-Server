package modstore

import (
	"encoding/json"
	"net/http"
	"strings"
)

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

// HandleList answers GET /api/v1/store with the full catalog plus the
// installed state of every module.
func HandleList(s *Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		mods, err := s.List()
		if err != nil {
			writeErr(w, http.StatusInternalServerError, err.Error())
			return
		}
		st, err := s.Status("")
		if err != nil {
			writeErr(w, http.StatusInternalServerError, err.Error())
			return
		}
		installed := make(map[string]bool, len(st))
		for _, x := range st {
			installed[x.Module] = x.Installed
		}
		type entry struct {
			Module
			Installed bool `json:"installed"`
		}
		out := make([]entry, 0, len(mods))
		for _, m := range mods {
			out = append(out, entry{Module: m, Installed: installed[m.Name]})
		}
		writeJSON(w, http.StatusOK, map[string]any{"modules": out})
	}
}

// HandleAction answers POST /api/v1/store/{name}/{install|remove|status}.
func HandleAction(s *Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost && r.Method != http.MethodGet {
			writeErr(w, http.StatusMethodNotAllowed, "use GET or POST")
			return
		}
		rest := strings.TrimPrefix(r.URL.Path, "/api/v1/store/")
		parts := strings.Split(strings.Trim(rest, "/"), "/")
		if len(parts) != 2 {
			if len(parts) == 1 && parts[0] != "" && r.Method == http.MethodGet {
				st, err := s.Status(parts[0])
				if err != nil {
					writeErr(w, http.StatusBadRequest, err.Error())
					return
				}
				writeJSON(w, http.StatusOK, map[string]any{"status": st})
				return
			}
			writeErr(w, http.StatusNotFound, "expected /api/v1/store/{name}/{action}")
			return
		}
		name, action := parts[0], parts[1]
		switch action {
		case "install":
			out, err := s.Install(name)
			if err != nil {
				writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error(), "output": out})
				return
			}
			writeJSON(w, http.StatusOK, map[string]string{"module": name, "action": "install", "output": out})
		case "remove":
			out, err := s.Remove(name)
			if err != nil {
				writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error(), "output": out})
				return
			}
			writeJSON(w, http.StatusOK, map[string]string{"module": name, "action": "remove", "output": out})
		case "status":
			st, err := s.Status(name)
			if err != nil {
				writeErr(w, http.StatusBadRequest, err.Error())
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{"status": st})
		default:
			writeErr(w, http.StatusBadRequest, "unknown action "+action)
		}
	}
}
