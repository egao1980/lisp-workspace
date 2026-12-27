;;;; Install cl-stack-code from ghcr.io and dump a fast-start executable.
;;;; Driven by scripts/cl-stack-code.sh --build; not meant to be loaded by hand.
;;;;
;;;; Two runs, two images (CL_STACK_CODE_PHASE):
;;;;   install  loads the cl-repository client, installs cl-stack-code, its
;;;;            closure and cl-stack-code/acp's into the private tree, and
;;;;            writes the ASDF registry the dump uses (CL_STACK_CODE_REGISTRY).
;;;;   dump     a fresh image without the client: loads cl-stack-code and
;;;;            cl-stack-code/acp from that registry and dumps the executable.
;;;; The client has its own copies of shared systems (http-backend-async,
;;;; …) loaded. In its image cl-stack-code would run against those, older
;;;; than it requires (cl-repo: "stays loaded …, load the project in a fresh
;;;; image"): http-backend-async 0.2.25 instead of 0.2.27 lost live streaming.
;;;;
;;;; Env:
;;;;   CL_STACK_CODE_PHASE    install | dump
;;;;   CL_STACK_CODE_VERSION  OCI tag (required; the launcher pins it)
;;;;   CL_STACK_CODE_REGISTRY the registry file install writes and dump reads
;;;;   CL_STACK_CODE_OUTPUT   executable path (dump)
;;;;   CL_STACK_CODE_CACHE    cache directory; OCI installs go to <cache>/systems-<version>/
;;;;   CL_STACK_CODE_NATIVES  file to list the foreign libraries the image reopens
;;;;   CL_STACK_CODE_COMPRESSION  the saved core (dump): auto (default: zstd when the
;;;;                          SBCL has :sb-core-compression), a zstd level, or no
;;;;   CL_REPOSITORY_DEST     the OCI-installed cl-repository client (default ~/.cl-repository-client)
;;;;
;;;; Everything printed while loading goes to stderr. The launcher runs
;;;; `ros +Q run`: no Quicklisp in the image, so ASDF is required here.
;;;; The structure follows lisp-mcp-launch.lisp.

(require :asdf)

(setf *debugger-hook*
      (lambda (c h)
        (declare (ignore h))
        (format *error-output* "~&cl-stack-code: ~A~%" c)
        (uiop:quit 1)))

(defun env (name &optional default)
  (let ((v (uiop:getenv name)))
    (if (and v (plusp (length v))) v default)))

(defun required-env (name)
  (or (env name) (error "~A is required" name)))

(defun systems-tree ()
  "The private tree of this version. One per version: an install keeps every
installed copy that meets its dependents' floors, so in a tree shared with an
older version a backend of last month met a protocol of today (#285)."
  (uiop:ensure-directory-pathname
   (merge-pathnames (format nil "systems-~A/" (required-env "CL_STACK_CODE_VERSION"))
                    (uiop:ensure-directory-pathname
                     (env "CL_STACK_CODE_CACHE"
                          (namestring (uiop:xdg-cache-home "cl-stack-code/")))))))

(defun provider-systems ()
  "cl-stack-code/<name> for each name in CL_STACK_CODE_PROVIDERS."
  (mapcar (lambda (name) (format nil "cl-stack-code/~A" name))
          (remove "" (uiop:split-string (env "CL_STACK_CODE_PROVIDERS" "")
                                        :separator '(#\Space #\, #\Tab))
                  :test #'string=)))

(defun subsystem-dependencies (systems version)
  "The names cl-stack-code/acp and the PROVIDER-SYSTEMS depend on, read from the
cl-stack-code.asd installed under SYSTEMS."
  (asdf:load-asd (merge-pathnames (format nil "cl-stack-code/~A/cl-stack-code.asd" version) systems))
  (let ((names '()))
    (labels ((visit (dep)
               (cond ((atom dep)
                      (unless (equal (asdf:primary-system-name dep) "cl-stack-code")
                        (pushnew (string-downcase (string dep)) names :test #'equal)))
                     ((eq (first dep) :version) (visit (second dep)))
                     ((eq (first dep) :feature)
                      (when (uiop:featurep (second dep)) (visit (third dep)))))))
      (dolist (name (cons "cl-stack-code/acp" (provider-systems)))
        (mapc #'visit (asdf:system-depends-on (asdf:find-system name)))))
    (nreverse names)))

(defun install-from-oci ()
  "Install cl-stack-code and its closure into its private tree (never the shared
cl-repository tree), then write the dump image's registry, which sees neither
workspace checkouts nor the client's own copies. Nothing but the client is
loaded here."
  (let ((client (uiop:ensure-directory-pathname
                 (env "CL_REPOSITORY_DEST"
                      (namestring (merge-pathnames ".cl-repository-client/" (user-homedir-pathname))))))
        (systems (systems-tree))
        (version (required-env "CL_STACK_CODE_VERSION"))
        (registry-file (required-env "CL_STACK_CODE_REGISTRY")))
    (ensure-directories-exist systems)
    ;; The client installed from OCI (setup-client.sh, the tree the cl-repo CLI
    ;; runs), never a workspace checkout.
    (unless (uiop:directory-exists-p client)
      (error "no cl-repository client at ~A: install it with cl-repository's setup-client.sh (bootstrap.sh does)"
             client))
    (asdf:initialize-source-registry
     `(:source-registry (:tree ,(namestring client)) :ignore-inherited-configuration))
    (asdf:load-system "cl-repository-client")
    (format *error-output* "~&cl-stack-code: registry HTTP via ~(~A~)~%"
            (progn (uiop:symbol-call :cl-oci-client/http :ensure-http-backend)
              (uiop:symbol-call :cl-oci-client/http :http-backend-kind)))
    (setf (symbol-value (find-symbol "*SYSTEMS-ROOT*" "CL-REPOSITORY-CLIENT/INSTALLER")) systems)
    (uiop:symbol-call :cl-repo :add-registry "https://ghcr.io" :namespace "egao1980/cl-systems" :priority :prepend)
    (flet ((install (with)
             ;; → the source registry of a fresh image with the whole closure
             (nth-value 1 (uiop:symbol-call :cl-repo :ensure-systems "cl-stack-code" :version version
                                            :with with :default-source :oci :for-image :fresh))))
      ;; swank / slynk are install roots only: --lisp-image spawn starts images
      ;; that load them with ASDF from this tree.
      (let ((with (list "swank" "slynk")))
        (install with)
        ;; The install resolves the primary system. cl-stack-code/acp (--acp) has
        ;; deps of its own (acp-protocol, acp-backend-stdio,
        ;; egao1980/cl-stack-code#38), and so have the optional in-process
        ;; providers (cl-stack-code#80), which are installed only, never dumped:
        ;; the binary loads one when a model designator names it.
        (let ((registry (install (append with (subsystem-dependencies systems version)))))
          (with-open-file (out registry-file :direction :output :if-exists :supersede)
            (with-standard-io-syntax
                (let ((*print-readably* nil))
                  (prin1 registry out)
                  (terpri out)))))))))

(defun core-compression ()
  "The :compression argument for the saved core, from CL_STACK_CODE_COMPRESSION:
auto (default) or yes = SBCL's default zstd level, a number = that level,
no / 0 = none. NIL whenever the Lisp lacks :sb-core-compression."
  (let ((value (string-downcase (env "CL_STACK_CODE_COMPRESSION" "auto"))))
    (cond ((not (member :sb-core-compression *features*)) nil)
          ((member value '("no" "0" "off" "false" "nil") :test #'equal) nil)
          ((every #'digit-char-p value) (parse-integer value))
          (t t))))

(defun load-and-dump ()
  (let* ((version (required-env "CL_STACK_CODE_VERSION"))
         (output (required-env "CL_STACK_CODE_OUTPUT"))
         (registry (with-open-file (in (required-env "CL_STACK_CODE_REGISTRY"))
                     (with-standard-io-syntax (read in)))))
    (asdf:initialize-source-registry registry)
    (let ((*standard-output* *error-output*))
      (asdf:load-system "cl-stack-code")
      (asdf:load-system "cl-stack-code/acp"))
    (let ((loaded (asdf:component-version (asdf:find-system "cl-stack-code"))))
      (unless (equal loaded version)
        (error "cl-stack-code ~A was loaded, not the pinned ~A" loaded version)))
    (format *error-output* "~&cl-stack-code: http-backend-async ~A, llm-protocol-openai ~A~%"
            (asdf:component-version (asdf:find-system "http-backend-async"))
            (asdf:component-version (asdf:find-system "llm-protocol-openai")))
    (ensure-directories-exist output)
    ;; cl-stack-code needs its natives (libuv for HTTP, libcrypto for TLS):
    ;; the saved image reopens them at startup. Some live in the client's
    ;; versioned tree, so list them: the launcher rebuilds when one is gone
    ;; (a client upgrade).
    (let ((natives (env "CL_STACK_CODE_NATIVES")))
      (when natives
        (with-open-file (out natives :direction :output :if-exists :supersede)
          (when (find-package "CFFI")
            (dolist (lib (uiop:symbol-call :cffi :list-foreign-libraries :loaded-only t))
              (let ((path (uiop:symbol-call :cffi :foreign-library-pathname lib)))
                (when (and path (uiop:absolute-pathname-p (pathname path)))
                  (format out "~A~%" (namestring path)))))))))
    (format *error-output* "~&cl-stack-code: writing ~A~%" output)
    ;; DUMP-IMAGE clears ASDF's configuration and the restored image
    ;; re-initializes the default registry: put this one back, or
    ;; --lisp-image spawn cannot find swank / slynk in the private tree.
    (setf uiop:*image-entry-point*
          (lambda ()
            (asdf:initialize-source-registry registry)
            (uiop:symbol-call :cl-stack-code :main)))
    (let ((compression (core-compression)))
      (format *error-output* "~&cl-stack-code: core compression ~A~%"
              (cond ((null compression) "off")
                    ((eq compression t) "zstd")
                    (t (format nil "zstd level ~D" compression))))
      (apply #'uiop:dump-image output :executable t
             (and compression (list :compression compression))))))

(let ((phase (env "CL_STACK_CODE_PHASE" "install")))
  (cond ((string= phase "install")
         (let ((*standard-output* *error-output*))
           (install-from-oci)))
        ((string= phase "dump") (load-and-dump))
        (t (error "CL_STACK_CODE_PHASE is ~S, not install or dump" phase))))
