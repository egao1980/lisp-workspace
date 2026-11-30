---
description: New .asd — natives via asdf-native; :cl-repo only for custom overlays; :oci is the implied dep source
# Claude Code
paths:
  - "**/*.asd"
# Cursor
globs: "**/*.asd"
alwaysApply: false
---

# New first-party `.asd`

`:depends-on` is fetched from OCI by default. Do not pin sources.

- **Source-only:** honest `:version` / `:depends-on` / `foo/tests`. **No** `:properties (:cl-repo …)`.
- **Natives:** `:defsystem-depends-on ("asdf-native")` and a `(:native-library "name")` component per library. Publishing makes each platform's overlay from them, and `:cffi-libraries` defaults to the component names. No `:cl-repo` block.
- **`:cl-repo`** only for a custom overlay: headers, data files, named flavours, extra platforms (`:overlays`; they fold into the native ones).
- **Never** `:sources (("foo" :oci))` — that restates the default.
- **Never** `:sources (("foo" :ql))`.

Skill **asdf**.
