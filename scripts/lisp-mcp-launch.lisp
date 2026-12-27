;;;; Load lisp-mcp and either serve or dump a fast-start executable.
;;;; Driven by scripts/lisp-mcp.sh; not meant to be loaded by hand.
;;;;
;;;; Env:
;;;;   LISP_MCP_ACTION   install: with the cl-repository client, install lisp-mcp into
;;;;                     <cache>/systems/ and write LISP_MCP_REGISTRY; lisp-mcp is not loaded
;;;;                     | serve (default) | build: no client in the image; load lisp-mcp
;;;;                     with the registry the install step wrote, then serve or dump
;;;;   LISP_MCP_SOURCE   oci (default: the published package from ghcr.io/egao1980/cl-systems)
;;;;                     | checkout (the workspace's own lisp-mcp and first-party deps)
;;;;   LISP_MCP_VERSION  OCI tag for SOURCE=oci (default: newest)
;;;;   LISP_MCP_REGISTRY file with the source-registry form of the private tree (SOURCE=oci)
;;;;   LISP_MCP_OUTPUT   executable path for ACTION=build
;;;;   LISP_MCP_CACHE    cache directory; OCI installs go to <cache>/systems/
;;;;   LISP_MCP_COMPRESSION  the saved core (ACTION=build): auto (default: zstd when the
;;;;                     SBCL has :sb-core-compression), a zstd level, or no
;;;;   LISP_MCP_WORKSPACE  workspace root (for SOURCE=checkout)
;;;;   CL_REPOSITORY_DEST  the OCI-installed cl-repository client (default ~/.cl-repository-client)
;;;;   LISP_MCP_ARGS     server arguments, separated by ASCII 31 (unit separator)
;;;;
;;;; stdout carries JSON-RPC when serving, so everything printed while loading
;;;; goes to stderr.
;;;;
;;;; lisp-mcp.sh runs `ros +Q run`: no Quicklisp in the image (roswell's -Q, and a
;;;; plain `ros run`, load it), so ASDF is required here.

#-miser (require :asdf)

#+miser
(progn
  ;; the FFI module first: with ASDF there, REQUIRE would look for it in the
  ;; user's whole source registry
  (require "miser-ffi")
  (require "asdf"))

(setf *debugger-hook*
      (lambda (c h)
        (declare (ignore h))
        (format *error-output* "~&lisp-mcp: ~A~%" c)
        (uiop:quit 1)))

(defun env (name &optional default)
  (let ((v (uiop:getenv name)))
    (if (and v (plusp (length v))) v default)))

(defparameter *workspace*
  (uiop:ensure-directory-pathname
   (env "LISP_MCP_WORKSPACE" (namestring (merge-pathnames "../../" (uiop:pathname-directory-pathname *load-truename*))))))

(defparameter *first-party*
  '("lisp-mcp" "lisp-source-protocol" "repl-protocol" "repl-backend-swank" "repl-backend-slynk"
    "repl-backend-python" "repl-backend-shell" "repl-backend-cdp" "repl-backend-powershell"
    "mcp-protocol" "mcp-backend-stdio" "mcp-backend-streamable-http" "rpc-protocol" "rpc-protocol-json"
    "rpc-backend-stdio" "rpc-backend-http" "process-protocol" "process-backend-uiop"
    "schema-protocol" "schema-protocol-json" "sse-protocol" "http-protocol" "http-server-protocol")
  "Workspace checkouts used by SOURCE=checkout, when present.")

(defparameter *install-roots*
  '("swank" "slynk"
    ;; lisp-mcp >= 0.8.0: optional runtimes for repl-spawn (python, shell, node / page, powershell)
    "repl-backend-python" "repl-backend-shell" "repl-backend-cdp" "repl-backend-powershell"
    ;; lisp-mcp/http (--transport http, lisp-mcp#118); the build also loads it.
    ;; Its HTTP server (http-server-backend-async since lisp-mcp 0.27.0, #85)
    ;; comes with lisp-mcp/http's own dependencies (HTTP-DEPENDENCIES)
    "mcp-backend-streamable-http")
  "Systems installed next to lisp-mcp in its private tree that the server does
not load at start: repl-spawn images load swank / slynk with ASDF from this
tree, and the server looks the others up when a call or an option asks for one.")

(defparameter *host-features*
  (let ((miser (env "LISP_MCP_MISER")))
    (and miser
         (remove-if-not #'keywordp
                        (uiop:run-program (list miser "--eval" "(progn (require \"asdf\") (prin1 *features*))")
                                          :output :form))))
  "In the install step, the *FEATURES* of the Miser that will load the server
(LISP_MCP_MISER, #306), else NIL: this Lisp and that one share the private tree,
so it gets the dependencies of both.")

(defun some-lisp-featurep (expression)
  "True when a Lisp that uses the private tree has the features of EXPRESSION."
  (or (uiop:featurep expression)
      (and *host-features* (uiop:featurep expression *host-features*))))

(defun load-from-checkouts ()
  "Load lisp-mcp from the workspace checkouts. Everything else (third-party
systems, first-party ones with no checkout) comes from the private tree the
install step filled."
  (asdf:initialize-source-registry
   `(:source-registry
     ,@(loop for name in *first-party*
             for dir = (merge-pathnames (concatenate 'string name "/") *workspace*)
             when (uiop:directory-exists-p dir) collect `(:tree ,(namestring dir)))
     ,@(if (uiop:file-exists-p (registry-file))
           (rest (uiop:read-file-form (registry-file)))
           '(:inherit-configuration))))
  (asdf:load-system "lisp-mcp")
  (asdf:load-system "lisp-mcp/http"))

(defun cache-directory ()
  (uiop:ensure-directory-pathname (env "LISP_MCP_CACHE" (namestring (uiop:xdg-cache-home "lisp-mcp/")))))

(defun systems-directory ()
  "The private tree lisp-mcp and its closure are installed into (never the
shared cl-repository tree: its other systems' init files are not ours to load)."
  (uiop:ensure-directory-pathname (merge-pathnames "systems/" (cache-directory))))

(defun registry-file ()
  "Where the install step leaves the source registry for the image that loads lisp-mcp."
  (pathname (or (env "LISP_MCP_REGISTRY") (error "LISP_MCP_REGISTRY is required"))))

(defun newest-version (versions)
  "The greatest of the directory names VERSIONS; one that is not a dotted
number (a commit) sorts last."
  (flet ((numbers (version)
           (let ((parts (uiop:split-string version :separator ".")))
             (and (every (lambda (part) (and (plusp (length part)) (every #'digit-char-p part))) parts)
                  (mapcar #'parse-integer parts)))))
    (first (sort (copy-list versions)
                 (lambda (a b)
                   (let ((na (numbers a)) (nb (numbers b)))
                     (cond ((and na nb) (loop for x in na for y in nb
                                              do (cond ((> x y) (return t)) ((< x y) (return nil)))
                                              finally (return (> (length na) (length nb)))))
                           (na t)
                           (nb nil)
                           (t (string> a b)))))))))

(defun outside-tree (systems roots)
  "Packages in the dependency closure of ROOTS that ASDF finds outside SYSTEMS,
the private tree, and that have no directory in it. The client counts a system
its own image finds (cl-stack-ssl, event-backend-libuv in the client's tree) as
installed and leaves it out; the server's image has no such tree."
  (let ((outside '()))
    (dolist (name (dependency-closure roots) (nreverse outside))
      (let ((package (asdf:primary-system-name name))
            (source (asdf:system-source-directory name)))
        (unless (or (member package '("asdf" "uiop") :test #'equal)
                    (null source)
                    (uiop:subpathp source systems)
                    (uiop:directory-exists-p (merge-pathnames (format nil "~A/" package) systems)))
          (pushnew package outside :test #'equal))))))

(defun installed-registry (systems version resolved)
  "The source-registry form for SYSTEMS, the private tree. The tree holds a
directory per system and version, and ASDF takes the first .asd it meets: so a
system with several versions gets a preference entry, the one RESOLVED (alist
name → version from this install) names, else the newest. lisp-mcp is VERSION."
  (flet ((leaf (dir) (car (last (pathname-directory dir)))))
    `(:source-registry
      ,@(loop for system-dir in (uiop:subdirectories systems)
              for name = (leaf system-dir)
              for versions = (mapcar #'leaf (uiop:subdirectories system-dir))
              for wanted = (or (and (equal name "lisp-mcp") version)
                               (cdr (assoc name resolved :test #'string-equal)))
              when (rest versions)
                collect `(:tree ,(namestring
                                  (merge-pathnames
                                   (format nil "~A/" (if (member wanted versions :test #'equal)
                                                         wanted
                                                         (newest-version versions)))
                                   system-dir))))
      (:tree ,(namestring systems))
      :ignore-inherited-configuration)))

(defun http-dependencies (systems version)
  "The dependencies of lisp-mcp/http in the installed lisp-mcp.asd under SYSTEMS.
Installing lisp-mcp resolves its primary system only, and the install keeps what
is already in the tree: so these are installed again at their newest version
(lisp-mcp#118). A (:version NAME V) there is a floor, never the version to
install: an exact 0.9.0 sits beside the 0.10.0 others need (#278)."
  (let ((asd (merge-pathnames (format nil "lisp-mcp/~@[~A/~]lisp-mcp.asd" version) systems)))
    (when (probe-file asd)
      (asdf:load-asd asd)
      (let ((http (asdf:find-system "lisp-mcp/http" nil)))
        (when http
          (loop for dep in (asdf:system-depends-on http)
                for name = (cond ((stringp dep) dep)
                                 ((and (consp dep) (eq (first dep) :version)) (second dep)))
                when (and name (not (equal name "lisp-mcp")))
                  collect name))))))

(defun unmet-floors (roots)
  "(name . minimum) for each (:version NAME MINIMUM) in the dependency closure of
ROOTS that the NAME ASDF finds does not meet (or that it does not find), the
highest minimum per name. An unversioned dependency keeps an old copy in the
tree: the floor a newer dependent declares then has it installed again (#278)."
  (let ((floors (make-hash-table :test 'equal)))
    (dolist (name (dependency-closure roots))
      (let ((system (asdf:find-system name nil)))
        (when system
          (dolist (dep (asdf:system-depends-on system))
            (when (and (consp dep) (eq (first dep) :version))
              (let* ((dep-name (string-downcase (string (second dep))))
                     (minimum (third dep))
                     (found (asdf:find-system dep-name nil)))
                (unless (and found (asdf:version-satisfies found minimum))
                  (let ((old (gethash dep-name floors)))
                    (when (or (null old) (uiop:version< old minimum))
                      (setf (gethash dep-name floors) minimum))))))))))
    (sort (loop for name being the hash-keys of floors using (hash-value minimum)
                collect (cons name minimum))
          #'string< :key #'car)))

(defun install-from-oci ()
  "Step 1, in an image with the cl-repository client: install lisp-mcp and its
closure into the private tree and write the source registry for it. lisp-mcp is
not loaded here. The client brings its own HTTP and TLS stacks with natives
from its versioned tree; an image saved from this one would carry them (and
they are gone after a client upgrade), so the server is loaded in another
process (step 2, LOAD-FROM-REGISTRY)."
  (let ((client (uiop:ensure-directory-pathname
                 (env "CL_REPOSITORY_DEST"
                      (namestring (merge-pathnames ".cl-repository-client/" (user-homedir-pathname))))))
        (systems (systems-directory))
        (version (env "LISP_MCP_VERSION"))
        (file (registry-file)))
    (ensure-directories-exist systems)
    ;; The client is the one installed from OCI (setup-client.sh, the same tree
    ;; the cl-repo CLI runs), never a workspace checkout.
    (unless (uiop:directory-exists-p client)
      (error "no cl-repository client at ~A: install it with cl-repository's setup-client.sh (bootstrap.sh does)"
             client))
    (asdf:initialize-source-registry
     `(:source-registry (:tree ,(namestring client)) :ignore-inherited-configuration))
    (asdf:load-system "cl-repository-client")
    (format *error-output* "~&lisp-mcp: registry HTTP via ~(~A~)~%"
            (progn (uiop:symbol-call :cl-oci-client/http :ensure-http-backend)
              (uiop:symbol-call :cl-oci-client/http :http-backend-kind)))
    (setf (symbol-value (find-symbol "*SYSTEMS-ROOT*" "CL-REPOSITORY-CLIENT/INSTALLER")) systems)
    (uiop:symbol-call :cl-repo :add-registry "https://ghcr.io" :namespace "egao1980/cl-systems" :priority :prepend)
    ;; The client skips what its own image has loaded (usocket, cffi, ...): the
    ;; server's image has none of that, so everything goes into the private tree.
    (progv (list (find-symbol "*PROTECT-LOADED-SYSTEMS*" "CL-REPOSITORY-CLIENT/PROTECTED-SYSTEMS")
                 (uiop:find-symbol* '#:*target-lisps* :cl-repository-client/target-lisps))
        (list nil
              (and *host-features*
                   (list (uiop:symbol-call :cl-repository-client/target-lisps '#:running-target)
                         (uiop:symbol-call :cl-repository-client/target-lisps '#:make-target
                                           "miser" *host-features* '("asdf" "uiop")))))
      (uiop:symbol-call :cl-repo :ensure-systems "lisp-mcp" :version version :default-source :oci
                        :with *install-roots*)
      (let ((http (http-dependencies systems version)))
        (when http
          (uiop:symbol-call :cl-repo :ensure-systems http :default-source :oci :force t))))
    (loop with roots = (list* "lisp-mcp" "lisp-mcp/http" *install-roots*)
              repeat 5
              for outside = (progn
                              ;; the private tree first, so that only what it lacks is found in the client's
                              (asdf:initialize-source-registry
                               `(:source-registry ,@(butlast (rest (installed-registry systems version nil)))
                                                  (:tree ,(namestring client))
                                 :ignore-inherited-configuration))
                              (outside-tree systems roots))
              for floors = (unmet-floors roots)
              while (or outside floors)
              do (when outside
                   (format *error-output* "~&lisp-mcp: also installing ~{~A~^, ~} (the client has its own copy)~%" outside)
                   (uiop:symbol-call :cl-repo :ensure-systems outside :default-source :oci :force t))
                 (loop for (name . minimum) in floors
                       do (format *error-output* "~&lisp-mcp: installing ~A ~A or later (a dependent's floor)~%" name minimum)
                          (uiop:symbol-call :cl-repo :ensure-systems name :minimum minimum :default-source :oci))
              finally (when (or outside floors)
                        (error "could not install ~{~A~^, ~} into ~A"
                               (append outside (loop for (name . minimum) in floors
                                                     collect (format nil "~A ~A or later" name minimum)))
                               systems)))
    (unless (uiop:directory-exists-p
             (merge-pathnames (format nil "lisp-mcp/~@[~A/~]" version) systems))
      (error "lisp-mcp ~@[~A ~]could not be installed from ghcr.io/egao1980/cl-systems" version))
    (let* ((locked (find-symbol "*LOCKED-VERSIONS*" "CL-REPOSITORY-CLIENT/ASDF-INTEGRATION"))
           (form (installed-registry systems version (and locked (boundp locked) (symbol-value locked))))
           (temporary (format nil "~A.tmp.~D" (namestring file) (random 1000000 (make-random-state t)))))
      (ensure-directories-exist file)
      (with-open-file (out temporary :direction :output :if-exists :supersede)
        (with-standard-io-syntax
            (let ((*print-readably* nil))
              (prin1 form out)
              (terpri out))))
      (rename-file temporary file)
      (format *error-output* "~&lisp-mcp: registry written to ~A~%" (namestring file)))))

(defun load-from-registry ()
  "Step 2, in a fresh image without the client: load lisp-mcp from the private
tree with plain ASDF. What the server loads later (a repl backend, the HTTP
transport, their natives) then loads fresh from the same tree. → the registry form."
  (let ((form (uiop:read-file-form (registry-file)))
        (systems (systems-directory))
        (version (env "LISP_MCP_VERSION")))
    (asdf:initialize-source-registry form)
    (progn
      (asdf:load-system "lisp-mcp")
      ;; lisp-mcp#118: the one shared server runs --transport http; load it now, so
      ;; a start (and the client's headersHelper waiting on it) does not compile it
      (asdf:load-system "lisp-mcp/http"))
    (let ((source (asdf:system-source-directory "lisp-mcp")))
      (unless (uiop:subpathp source systems)
        (error "lisp-mcp was loaded from ~A, not from the OCI install" source)))
    (when (and version (not (equal version (asdf:component-version (asdf:find-system "lisp-mcp")))))
      (error "lisp-mcp ~A was loaded, not ~A" (asdf:component-version (asdf:find-system "lisp-mcp")) version))
    form))

(defun dependency-closure (roots)
  "(values systems contribs): the names in the dependency closure of the
systems ROOTS that ASDF finds, and the SBCL contribs (sb-cltl2, sb-posix, ...)
among them. Nothing is loaded: the .asd files are read."
  (let ((seen (make-hash-table :test 'equal))
        (systems '())
        (contribs '()))
    (labels ((visit (dependency)
               (cond ((consp dependency)
                      (case (first dependency)
                        (:version (visit (second dependency)))
                        (:feature (when (some-lisp-featurep (second dependency)) (visit (third dependency))))
                        (:require (pushnew (string-downcase (string (second dependency))) contribs
                                           :test #'equal))))
                     (t (let ((name (string-downcase (string dependency))))
                          (unless (gethash name seen)
                            (setf (gethash name seen) t)
                            (if (and (> (length name) 3) (string= "sb-" name :end2 3))
                                (pushnew name contribs :test #'equal)
                                (let ((system (asdf:find-system name nil)))
                                  (when system
                                    (push name systems)
                                    (mapc #'visit (asdf:system-defsystem-depends-on system))
                                    (mapc #'visit (asdf:system-depends-on system)))))))))))
      (mapc #'visit roots))
    (values (nreverse systems) (sort contribs #'string<))))

(defun preload-contribs ()
  "Load the contribs (SBCL's, Miser's modules) that the systems the server may
load later need. A saved executable has no SBCL_HOME: `(require :sb-cltl2)`
would fail in it."
  (dolist (name (nth-value 1 (dependency-closure (list* "lisp-mcp/http" *install-roots*))))
    (format *error-output* "~&lisp-mcp: the image takes the contrib ~A~%" name)
    (require #+miser name #-miser (string-upcase name))))

(defparameter *registry*
  (let ((*standard-output* *error-output*)
        (action (env "LISP_MCP_ACTION" "serve")))
    (cond ((string-equal action "install")
           (install-from-oci)
           (uiop:quit 0))
          ((string-equal (env "LISP_MCP_SOURCE" "oci") "checkout")
           (load-from-checkouts)
           asdf/source-registry:*source-registry-parameter*)
          (t (load-from-registry))))
  "The source registry lisp-mcp was loaded with.")

(defun core-compression ()
  "The :compression argument for the saved core, from LISP_MCP_COMPRESSION:
auto (default) or yes = SBCL's default zstd level, a number = that level,
no / 0 = none. NIL whenever the Lisp lacks :sb-core-compression."
  (let ((value (string-downcase (env "LISP_MCP_COMPRESSION" "auto"))))
    (cond ((not (member :sb-core-compression *features*)) nil)
          ((member value '("no" "0" "off" "false" "nil") :test #'equal) nil)
          ((every #'digit-char-p value) (parse-integer value))
          (t t))))

(defun server-args ()
  (let ((raw (env "LISP_MCP_ARGS")))
    (and raw (uiop:split-string raw :separator (list (code-char 31))))))

#+miser
(defun reopen-libraries ()
  "A saved Miser image starts with its foreign libraries closed: CFFI opens the
ones it had by the same paths. Not cl-stack-ssl's: its own start hook has
opened them by now, and closing them again would bind the TLS functions to the
system LibreSSL. The same as cl-repository's roswell/miser-host.lisp."
  (when (find-package "CFFI")
    (let ((open (and (find-package "CL-STACK-SSL/PATHS")
                     (uiop:symbol-call :cl-stack-ssl/paths '#:overlay-libraries))))
      (uiop:symbol-call :cffi '#:reload-foreign-libraries
                        :test (lambda (name)
                                (and (uiop:symbol-call :cffi '#:foreign-library-loaded-p name)
                                     (not (member name open))))))))

(defun save-server (output registry)
  "Write this image to OUTPUT, an executable that serves with its command line.
DUMP-IMAGE clears ASDF's configuration and the restored image re-initializes
the *default* registry: REGISTRY is put back, or the server cannot find swank /
slynk and the optional backends in the private tree."
  (flet ((serve (args)
           (asdf:initialize-source-registry registry)
           (uiop:symbol-call :lisp-mcp :main :args args)))
    #+miser
    (progn
      (uiop:call-image-dump-hook)
      (miser-exe:save-executable output
                                 :toplevel (lambda ()
                                             (reopen-libraries)
                                             (uiop:call-image-restore-hook)
                                             (serve (miser-sys:program-arguments))
                                             (uiop:quit 0))))
    #-miser
    (let ((compression (core-compression)))
      (format *error-output* "~&lisp-mcp: core compression ~A~%"
              (cond ((null compression) "off")
                    ((eq compression t) "zstd")
                    (t (format nil "zstd level ~D" compression))))
      (setf uiop:*image-entry-point* (lambda () (serve (uiop:command-line-arguments))))
      (apply #'uiop:dump-image output :executable t
             (and compression (list :compression compression))))))

(if (string-equal (env "LISP_MCP_ACTION" "serve") "build")
    (let ((output (or (env "LISP_MCP_OUTPUT") (error "LISP_MCP_OUTPUT is required to build"))))
      (ensure-directories-exist output)
      (let ((*standard-output* *error-output*))
        (preload-contribs))
      ;; This image has only lisp-mcp, loaded from the private tree. A native
      ;; library it holds is reopened by path when the executable starts, so
      ;; say which: one outside the private tree and the OS is a build error
      ;; waiting for a client upgrade.
      (when (find-package "CFFI")
        (dolist (lib (uiop:symbol-call :cffi :list-foreign-libraries :loaded-only t))
          (format *error-output* "~&lisp-mcp: the image keeps foreign library ~A (~A)~%"
                  (uiop:symbol-call :cffi :foreign-library-name lib)
                  (uiop:symbol-call :cffi :foreign-library-pathname lib))))
      (format *error-output* "~&lisp-mcp: writing ~A~%" output)
      (save-server output *registry*))
    (progn
      (uiop:symbol-call :lisp-mcp :main :args (server-args))
      (uiop:quit 0)))
