package tailbridge

import (
	"encoding/json"
	"strings"
	"testing"
)

// TestStatusDataStorageValidation pins the storage fields added for the
// controller's device page: zero means "unknown", a half-filled pair or an
// impossible pair must be rejected so a buggy host cannot make the controller
// render nonsense.
func TestStatusDataStorageValidation(t *testing.T) {
	base := StatusData{State: "ready", UpdatedAt: 1}
	cases := []struct {
		name    string
		total   int64
		free    int64
		wantErr bool
	}{
		{"unknown", 0, 0, false},
		{"reported", 128_000_000_000, 64_000_000_000, false},
		{"full disk", 128_000_000_000, 0, false},
		{"empty disk", 128_000_000_000, 128_000_000_000, false},
		{"free without total", 0, 1024, true},
		{"negative total", -1, 0, true},
		{"negative free", 1024, -1, true},
		{"free exceeds total", 1024, 2048, true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			value := base
			value.StorageTotalBytes = tc.total
			value.StorageFreeBytes = tc.free
			err := value.validate()
			if tc.wantErr && err == nil {
				t.Fatalf("expected error for total=%d free=%d", tc.total, tc.free)
			}
			if !tc.wantErr && err != nil {
				t.Fatalf("unexpected error for total=%d free=%d: %v", tc.total, tc.free, err)
			}
		})
	}
}

// TestStatusDataStorageJSONRoundTrip proves the wire names the controller
// reads are exactly the ones the host writes, and that omitting them stays
// valid (old hosts keep working).
func TestStatusDataStorageJSONRoundTrip(t *testing.T) {
	raw := []byte(`{"telephonyReady":true,"batteryPercent":50,"charging":false,` +
		`"network":"LTE","state":"ready","updatedAt":7,"storageTotalBytes":1000,"storageFreeBytes":250}`)
	var decoded StatusData
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if err := decoded.validate(); err != nil {
		t.Fatalf("validate: %v", err)
	}
	if decoded.StorageTotalBytes != 1000 || decoded.StorageFreeBytes != 250 {
		t.Fatalf("storage fields not decoded: %+v", decoded)
	}

	var legacy StatusData
	if err := json.Unmarshal([]byte(`{"telephonyReady":true,"batteryPercent":50,"charging":false,`+
		`"network":"LTE","state":"ready","updatedAt":7}`), &legacy); err != nil {
		t.Fatalf("legacy unmarshal: %v", err)
	}
	if err := legacy.validate(); err != nil {
		t.Fatalf("legacy status must stay valid: %v", err)
	}
}

func TestCallLogRequestValidation(t *testing.T) {
	cases := []struct {
		name    string
		req     CallLogRequest
		wantErr bool
	}{
		{"empty", CallLogRequest{}, false},
		{"page", CallLogRequest{ProfileID: "sim1", Cursor: "42", Limit: 100}, false},
		{"bad profile", CallLogRequest{ProfileID: "SIM1"}, true},
		{"limit too large", CallLogRequest{Limit: 101}, true},
		{"negative limit", CallLogRequest{Limit: -1}, true},
		{"cursor too long", CallLogRequest{Cursor: strings.Repeat("a", 129)}, true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := tc.req.validate()
			if tc.wantErr && err == nil {
				t.Fatalf("expected error for %+v", tc.req)
			}
			if !tc.wantErr && err != nil {
				t.Fatalf("unexpected error for %+v: %v", tc.req, err)
			}
		})
	}
}

func TestCallLogRecordValidation(t *testing.T) {
	valid := CallLogRecord{
		CallID: "cl42", ProfileID: "sim1", Number: "+8613800000000",
		Direction: CallLogIncoming, StartedAt: 1_700_000_000_000, DurationSec: 12,
	}
	if err := valid.validate(); err != nil {
		t.Fatalf("valid record rejected: %v", err)
	}
	if err := (CallLogRecord{CallID: "cl42", ProfileID: "sim1", Direction: CallLogUnknown}).validate(); err != nil {
		t.Fatalf("record without number must be valid: %v", err)
	}

	bad := map[string]CallLogRecord{
		"empty callId":     {CallID: "", ProfileID: "sim1", Direction: CallLogIncoming},
		"bad profile":      {CallID: "cl1", ProfileID: "nope!", Direction: CallLogIncoming},
		"bad direction":    {CallID: "cl1", ProfileID: "sim1", Direction: "answered"},
		"negative start":   {CallID: "cl1", ProfileID: "sim1", Direction: CallLogIncoming, StartedAt: -1},
		"duration too big": {CallID: "cl1", ProfileID: "sim1", Direction: CallLogIncoming, DurationSec: 86401},
		"bad number":       {CallID: "cl1", ProfileID: "sim1", Number: "(unknown)", Direction: CallLogIncoming},
	}
	for name, record := range bad {
		t.Run(name, func(t *testing.T) {
			if err := record.validate(); err == nil {
				t.Fatalf("expected error for %+v", record)
			}
		})
	}
}

func TestCallLogDataPageLimits(t *testing.T) {
	page := CallLogData{
		Entries: []CallLogRecord{
			{CallID: "cl2", ProfileID: "sim1", Direction: CallLogMissed, StartedAt: 2},
			{CallID: "cl1", ProfileID: "sim1", Direction: CallLogOutgoing, StartedAt: 1, DurationSec: 3},
		},
		NextCursor: "1",
		HasMore:    true,
	}
	if err := page.validate(); err != nil {
		t.Fatalf("valid page rejected: %v", err)
	}

	over := CallLogData{}
	for i := 0; i < 201; i++ {
		over.Entries = append(over.Entries, CallLogRecord{
			CallID: "cl1", ProfileID: "sim1", Direction: CallLogUnknown,
		})
	}
	if err := over.validate(); err == nil {
		t.Fatal("expected page with 201 entries to be rejected")
	}
}

// TestCallLogOpRegistration keeps the op table, the permission list and the
// per-connection gate in sync: a call_log request must be a client-to-host
// read gated by call.log, otherwise a paired controller would either be
// rejected outright or able to read the log without the permission.
func TestCallLogOpRegistration(t *testing.T) {
	spec, ok := opTable[OpCallLog]
	if !ok {
		t.Fatal("call_log is missing from opTable")
	}
	if spec.class != OpClassRead {
		t.Fatalf("call_log class = %q, want read", spec.class)
	}
	if !spec.clientToHost || !spec.hostToClient {
		t.Fatalf("call_log must flow in both directions: %+v", spec)
	}
	if spec.permission != PermCallLog {
		t.Fatalf("call_log permission = %q, want %q", spec.permission, PermCallLog)
	}
	if !ValidPermission(PermCallLog) {
		t.Fatal("call.log is not a valid permission")
	}
	if HasPermission([]Permission{PermStatusRead, PermSMSRead}, PermCallLog) {
		t.Fatal("call.log must not be implied by other permissions")
	}
	if !HasPermission([]Permission{PermStatusRead, PermCallLog}, PermCallLog) {
		t.Fatal("granted call.log was not honoured")
	}
}
