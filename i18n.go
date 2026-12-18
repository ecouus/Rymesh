package console

import (
	_ "embed"
	"sync"

	"rymesh/internal/i18n"
)

// The catalog translates console messages for command-line output and native clients.
//
//go:embed internal/i18n/en.json
var englishMessages []byte

var enCatalog = sync.OnceValue(func() *i18n.Catalog {
	c, _ := i18n.Parse(englishMessages)
	return c
})

var cliLang = sync.OnceValue(i18n.EnvLang)

// cliCatalog is the catalog for command-line output, nil for Chinese.
func cliCatalog() *i18n.Catalog {
	if cliLang() == "zh" {
		return nil
	}
	return enCatalog()
}

// T formats a command-line message in the terminal's language.
func T(format string, args ...any) string {
	return cliCatalog().Sprintf(format, args...)
}

// Tr translates a finished message (an error, say) for the terminal.
func Tr(msg string) string {
	return cliCatalog().Translate(msg)
}

// TranslateEN translates a message into English, for the Android app's own
// strings (mobile.Translate).
func TranslateEN(msg string) string {
	return enCatalog().Translate(msg)
}
