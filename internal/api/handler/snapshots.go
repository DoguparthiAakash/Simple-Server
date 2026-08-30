package handler

import (
	"encoding/json"
	"net/http"
)

func (api *API) HandleVMSnapshots(id string, w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		snaps, err := api.kvm.ListSnapshots(id)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, snaps)

	case http.MethodPost:
		var req struct {
			Name   string `json:"name"`
			Action string `json:"action"` // create, revert, delete
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid request")
			return
		}

		switch req.Action {
		case "create":
			if err := api.kvm.CreateSnapshot(id, req.Name); err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
		case "revert":
			if err := api.kvm.RevertSnapshot(id, req.Name); err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
		case "delete":
			if err := api.kvm.DeleteSnapshot(id, req.Name); err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
		default:
			writeError(w, http.StatusBadRequest, "invalid snapshot action")
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})

	default:
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}
