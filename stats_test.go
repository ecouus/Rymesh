package console

import (
	"encoding/json"
	"net/http/httptest"
	"testing"
)

func TestStatsEndpoint(t *testing.T) {
	s := &Server{}
	rec := httptest.NewRecorder()
	s.handleStats(rec, httptest.NewRequest("GET", "/api/stats", nil))
	if rec.Code != 200 {
		t.Fatalf("stats: %d %s", rec.Code, rec.Body)
	}
	var snap struct {
		Time      int64  `json:"time"`
		OS        string `json:"os"`
		Supported bool   `json:"supported"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &snap); err != nil {
		t.Fatal(err)
	}
	if snap.Time == 0 || snap.OS == "" {
		t.Errorf("snapshot = %s", rec.Body)
	}
}
