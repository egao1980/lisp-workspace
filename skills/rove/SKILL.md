---
name: rove
description: >-
  Rove quick ref (ok / signals / deftest-parametrize). For policy and runner choice use cl-unit-testing.
---

# Rove

Upstream: [fukamachi/rove](https://github.com/fukamachi/rove).  
Stack pin (parametrize): [`egao1980/rove`](https://github.com/egao1980/rove) via [cl-stack-systems `imports/rove`](https://github.com/egao1980/cl-stack-systems).

**Full guidance (default runner, `deftest-parametrize`, pins, ASDF):** skill **[cl-unit-testing](../cl-unit-testing/SKILL.md)**.

## Quick ref

```lisp
(deftest example
  (ok (= 1 1))
  (ok (signals (error "x") 'simple-error)))

(deftest-parametrize add
    ((a b expected)
     (1 2 3)
     (0 0 0))
  (ok (= (+ a b) expected)))
```

Run: `(asdf:test-system :my-lib)` with a `my-lib/tests` system that `:depends-on ((:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))` and `(unless (symbol-call :rove :run c) (error "tests failed for ~A" (component-name c)))` — `rove:run` returns NIL on failure without signalling, so always check it.
