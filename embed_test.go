package console

import (
	"bytes"
	"path/filepath"
	"testing"

	"rymesh/internal/config"
	"rymesh/internal/store"
)

func TestEmbeddedReopensLegacyAndroidData(t *testing.T) {
	for _, tc := range []struct {
		name string
		key  []byte
	}{
		{"Android Keystore", bytes.Repeat([]byte{7}, 32)},
		{"Go key file", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			filesDir := t.TempDir()
			cfg, err := embeddedConfig(filesDir)
			if err != nil {
				t.Fatal(err)
			}
			cfg.Language = "zh"
			if err := cfg.EnsureDirs(); err != nil {
				t.Fatal(err)
			}
			if err := config.SaveConfig(filepath.Join(filesDir, "config.json"), cfg); err != nil {
				t.Fatal(err)
			}
			legacy, err := store.OpenStore(cfg.DataDir)
			if err != nil {
				t.Fatal(err)
			}
			legacy.SetVaultKey(tc.key)
			const fixture = "legacy-device-test-password"
			err = legacy.SetDevicePassword("legacy-device", fixture)
			legacy.Close()
			if err != nil {
				t.Fatal(err)
			}

			console, err := StartEmbedded(filesDir, tc.key)
			if err != nil {
				t.Fatal(err)
			}
			defer console.Stop()
			if got := console.Language(); got != "zh" {
				t.Errorf("saved language = %q, want zh", got)
			}
			password, err := console.store.DevicePassword("legacy-device")
			if err != nil || password != fixture {
				t.Fatalf("could not reopen the sealed password: %v", err)
			}
		})
	}
}
