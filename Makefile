# Release binaries for every platform a node can run on. Nodes download their
# own from the GitHub release (`rymesh update`); a hub that has to push one
# over SSH uses the GitHub release too, or a build in dist/ when it is newer.
# The version of every program is the Go console's (internal/util/util.go).
VERSION := $(shell sed -n 's/^const Version = "\(.*\)"/\1/p' internal/util/util.go)
PLATFORMS := linux/amd64 linux/arm64 darwin/amd64 darwin/arm64
LDFLAGS := -s -w
# -trimpath keeps this machine's source paths out of the programs.
GOFLAGS_BUILD := -trimpath -ldflags "$(LDFLAGS)"

.PHONY: build test dist android release clean

build:
	go build $(GOFLAGS_BUILD) -o rymesh ./cmd/rymesh

test:
	go vet ./... && go test -race ./...

dist:
	@mkdir -p dist
	@for p in $(PLATFORMS); do \
		os=$${p%/*}; arch=$${p#*/}; \
		echo "building $$os/$$arch"; \
		CGO_ENABLED=0 GOOS=$$os GOARCH=$$arch go build $(GOFLAGS_BUILD) -o dist/rymesh_$${os}_$${arch} ./cmd/rymesh || exit 1; \
	done
	@# Releases carry every node program gzipped (nodes download these).
	@for p in $(PLATFORMS); do f=dist/rymesh_$${p%/*}_$${p#*/}; gzip -9 -n -c $$f > $$f.gz; done

# Flutter Android release with the embedded Go console. The APK carries no
# node programs: they come from the GitHub release when needed.
android:
	mkdir -p flutter_app/android/app/libs
	@# Keep the builder's home directory out of the Go library's build info.
	mkdir -p /tmp/rymesh-build && ln -sfn "$(CURDIR)" /tmp/rymesh-build/rymesh
	cd /tmp/rymesh-build/rymesh && gomobile bind -target=android/arm64 -androidapi 26 -javapkg dev.rymesh -trimpath -ldflags "$(LDFLAGS)" -o "$(CURDIR)/flutter_app/android/app/libs/rymesh.aar" ./mobile
	cd flutter_app && flutter build apk --release --target-platform android-arm64 --no-android-gradle-daemon
	cp flutter_app/build/app/outputs/flutter-apk/app-release.apk dist/Rymesh-Android.apk

# What a GitHub release offers, in dist/release/: the app, a gzipped node
# program per platform, `version`, SHA256SUMS and its ed25519 signature
# SHA256SUMS.sig. The key is read from $RYMESH_RELEASE_KEY (default
# ~/.config/rymesh/release-signing.key, outside the repository); the matching
# public key is compiled into internal/update/sums.go. Upload exactly the
# files listed below (older files left in dist/release/ are not part of it).
release: build dist android
	mkdir -p dist/release
	cp dist/Rymesh-Android.apk dist/rymesh_*.gz dist/release/
	echo $(VERSION) > dist/release/version
	cd dist/release && shasum -a 256 version Rymesh-Android.apk rymesh_*.gz > SHA256SUMS
	./rymesh release sign dist/release/SHA256SUMS
	./rymesh release verify dist/release/SHA256SUMS
	@echo "release $(VERSION): upload these files:"; cd dist/release && ls -l version Rymesh-Android.apk rymesh_*.gz SHA256SUMS SHA256SUMS.sig

clean:
	rm -rf dist rymesh flutter_app/build flutter_app/android/app/libs
