//go:build !darwin && !linux

package sysstats

func statfs(path string) (total, used, avail uint64, ok bool) { return 0, 0, 0, false }
