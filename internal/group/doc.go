// Package group is the scheduler behind group collaboration
// (docs/group-design.md). It only stores group messages, decides who speaks
// next and hands text to the official CLI as ordinary tasks; it never talks to
// a model provider.
package group
