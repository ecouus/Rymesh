package console

import (
	"net/http"

	"rymesh/internal/sysstats"
)

// machineStats samples this machine's hardware numbers while somebody is
// asking (the chat screen's status card), and sleeps otherwise.
var machineStats sysstats.Sampler

// handleStats answers with the latest hardware reading of this machine. A hub
// relays it to the conversation's device through /n/{node}/api/stats like any
// other API call. It reads hardware counters only.
func (s *Server) handleStats(w http.ResponseWriter, r *http.Request) {
	snap := machineStats.Latest(r.Context())
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, snap)
}
