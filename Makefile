# Release binaries for every platform a node can run on. The client uploads
# the matching one when it deploys a node over SSH (deploy.go looks in dist/).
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
	@# The apps carry the Linux node programs gzipped and upload them that way.
	@for a in amd64 arm64; do gzip -9 -n -c dist/rymesh_linux_$$a > dist/rymesh_linux_$$a.gz; done

# Flutter Android release with the embedded Go console and Linux node binaries.
android: dist
	mkdir -p flutter_app/android/app/libs flutter_app/android/app/src/main/assets/dist
	@# Keep the builder's home directory out of the Go library's build info.
	mkdir -p /tmp/rymesh-build && ln -sfn "$(CURDIR)" /tmp/rymesh-build/rymesh
	cd /tmp/rymesh-build/rymesh && gomobile bind -target=android/arm64 -androidapi 26 -javapkg dev.rymesh -trimpath -ldflags "$(LDFLAGS)" -o "$(CURDIR)/flutter_app/android/app/libs/rymesh.aar" ./mobile
	@# Use .gzip so Android packages the binaries without unpacking them.
	for a in amd64 arm64; do cp dist/rymesh_linux_$$a.gz flutter_app/android/app/src/main/assets/dist/rymesh_linux_$$a.gzip; done
	cd flutter_app && flutter build apk --release --target-platform android-arm64 --no-android-gradle-daemon
	cp flutter_app/build/app/outputs/flutter-apk/app-release.apk dist/Rymesh-Android.apk

# What a GitHub release offers for download, in dist/release/ with checksums.
release: android
	mkdir -p dist/release
	cp dist/Rymesh-Android.apk dist/rymesh_linux_amd64 dist/rymesh_linux_arm64 dist/release/
	cd dist/release && shasum -a 256 Rymesh-Android.apk rymesh_linux_amd64 rymesh_linux_arm64 > SHA256SUMS
	@echo "release $(VERSION): dist/release/"; ls -l dist/release

clean:
	rm -rf dist rymesh flutter_app/build flutter_app/android/app/libs flutter_app/android/app/src/main/assets/dist
