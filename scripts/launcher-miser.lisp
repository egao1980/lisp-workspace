;;;; Save this Miser image as a launcher's executable. Loaded by lisp-mcp-launch.lisp and by
;;;; launchers outside this repository, after ASDF. launcher-host.sh finds the Miser.

(defpackage :launcher-miser
  (:use :cl)
  (:export #:save))

(in-package :launcher-miser)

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

(defun save (output main)
  "Write this image to OUTPUT, an executable that calls MAIN with the list of its
command line arguments and exits 0 when MAIN returns. Does not return."
  (uiop:call-image-dump-hook)
  (miser-exe:save-executable output
                             :toplevel (lambda ()
                                         (reopen-libraries)
                                         (uiop:call-image-restore-hook)
                                         (funcall main (miser-sys:program-arguments))
                                         (uiop:quit 0))))
