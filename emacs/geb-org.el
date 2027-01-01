;;; geb-org.el --- Org-mode control plane for the geb Strange Loop agent -*- lexical-binding: t; -*-

;;; Commentary:
;; Thin `lispm-agent`-style Emacs / Org-mode interface to `geb-runtime` (Blood)
;; and `geb-kernel` (Lean 4):
;; - Renders proposed `with_transaction` plans as editable Org `WAITING` subtrees.
;; - `geb-org-approve-at-point` gates the (possibly user-edited) JSON plan through
;;   Lean 4 `check_plan`, executes it in Blood, and logs the outcome in Org.
;; - `geb-org-reject-at-point` cancels the subtree without running any effect.
;; - `geb-org-knowledge` renders a live Org buffer of Active, Stale, and Disputed
;;   Datalog facts for the current worktree.

;;; Code:

(require 'org)
(require 'json)
(require 'subr-x)

(defgroup geb-org nil
  "Org-mode control plane for geb."
  :group 'tools)

(defcustom geb-org-runtime-bin "geb-runtime"
  "Path to the compiled Blood `geb-runtime` executable."
  :type 'string
  :group 'geb-org)

(defcustom geb-org-kernel-bin "geb-kernel"
  "Path to the compiled Lean 4 `geb-kernel` executable."
  :type 'string
  :group 'geb-org)

(defcustom geb-org-llm-base-url "http://dgx-spark.local:8888/v1"
  "OpenAI-compatible base URL for `geb-org-prompt`."
  :type 'string
  :group 'geb-org)

(defcustom geb-org-llm-model "NemoChonk-Nano-Heretic"
  "Model ID served at `geb-org-llm-base-url`."
  :type 'string
  :group 'geb-org)

(defcustom geb-org-home (expand-file-name "~/.geb-agent")
  "Root directory for `geb` sessions, facts, and cache (mirrors `$GEB_HOME`)."
  :type 'directory
  :group 'geb-org)

(defvar-local geb-org-work-dir nil
  "Workspace directory associated with the current `geb` session buffer.")

(defvar geb-org-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c g p") #'geb-org-prompt)
    (define-key map (kbd "C-c g c") #'geb-org-continue)
    (define-key map (kbd "C-c g a") #'geb-org-approve-at-point)
    (define-key map (kbd "C-c g r") #'geb-org-reject-at-point)
    (define-key map (kbd "C-c g k") #'geb-org-knowledge)
    (define-key map (kbd "C-c g i") #'geb-org-insert-transaction)
    map)
  "Keymap for `geb-org-mode`.")

(define-minor-mode geb-org-mode
  "Minor mode for dedicated `geb` Org-mode session buffers."
  :lighter " geb"
  :keymap geb-org-mode-map)

(defun geb-org-session (&optional work-dir)
  "Open or switch to the dedicated `lispm-agent`-style Org session buffer for WORK-DIR.
Sessions are persisted under `geb-org-home`/sessions/<name>.org with
`#+TODO: WAITING | DONE CANCELED` configured so TODO state transitions work cleanly."
  (interactive (list (read-directory-name "geb session directory: " default-directory)))
  (let* ((dir (expand-file-name (or work-dir default-directory)))
         (clean (directory-file-name dir))
         (leaf (file-name-nondirectory clean))
         (sessions-dir (expand-file-name "sessions" geb-org-home))
         (session-file (expand-file-name (format "%s.org" leaf) sessions-dir)))
    (make-directory sessions-dir t)
    (let ((buf (find-file-noselect session-file)))
      (with-current-buffer buf
        (when (= (buffer-size) 0)
          (insert (format "#+TITLE: geb session: %s\n" leaf))
          (insert "#+TODO: WAITING | DONE CANCELED\n")
          (insert (format "#+PROPERTY: GEB_WORK_DIR %s\n\n" dir))
          (save-buffer))
        (org-mode)
        (org-set-regexps-and-options)
        (setq-local geb-org-work-dir dir)
        (geb-org-mode 1)
        (goto-char (point-max)))
      (pop-to-buffer buf)
      buf)))

(defun geb-org-insert-transaction (title plan-id work-dir effects steps-json)
  "Insert a `WAITING` Org subtree for a proposed `geb` transaction.
TITLE is the heading text, PLAN-ID the identifier, WORK-DIR the workspace root,
EFFECTS a list of effect names, and STEPS-JSON the JSON plan payload."
  (interactive
   (list
    (read-string "Transaction title: ")
    (read-string "Plan ID: " "plan-1")
    (read-directory-name "Work directory: " default-directory)
    '("ReadFS" "WriteFS" "FactWrite" "Approval" "Observe")
    "{\"steps\": []}"))
  (unless (bolp) (insert "\n"))
  (insert (format "* WAITING %s :geb:\n" title))
  (insert ":PROPERTIES:\n")
  (insert (format ":GEB_PLAN_ID: %s\n" plan-id))
  (insert (format ":GEB_WORK_DIR: %s\n" (expand-file-name work-dir)))
  (insert (format ":GEB_EFFECTS: %s\n" (string-join effects " ")))
  (insert ":END:\n\n")
  (insert "#+begin_src json :geb-plan\n")
  (insert (string-trim steps-json))
  (insert "\n#+end_src\n"))

(defcustom geb-org-debug t
  "When non-nil, log every `geb-runtime` invocation, stdout, and stderr to `*geb-debug*`."
  :type 'boolean
  :group 'geb-org)

(defun geb-org-collect-context ()
  "Collect top-level Org subtrees in the current buffer as conversation context,
skipping any subtree tagged `:ignore:` (just like `lispm-agent`)."
  (if (not (derived-mode-p 'org-mode))
      ""
    (let ((chunks nil))
      (save-excursion
        (goto-char (point-min))
        (while (re-search-forward "^\\* " nil t)
          (let* ((start (match-beginning 0))
                 (tags (org-get-tags nil t))
                 (end (save-excursion (org-end-of-subtree t t))))
            (unless (member "ignore" tags)
              (push (string-trim (buffer-substring-no-properties start end)) chunks))
            (goto-char end))))
      (string-join (nreverse chunks) "\n\n"))))

(defun geb-org-prompt (prompt &optional work-dir)
  "Prompt the local LLM via `geb-runtime plan` and insert a Lean-4-checked `WAITING` subtree.
Includes non-`:ignore:` turns from the current Org session buffer as multi-turn context.
Opens the dedicated `geb-org-session` buffer if not already in one.
No side effects are executed until you run `geb-org-approve-at-point`."
  (interactive
   (list
    (read-string "geb prompt: ")
    (or geb-org-work-dir
        (read-directory-name "Work directory: " default-directory))))
  (let* ((dir (expand-file-name (or work-dir geb-org-work-dir default-directory)))
         (buf (if geb-org-mode (current-buffer) (geb-org-session dir)))
         (history (with-current-buffer buf (geb-org-collect-context)))
         (hist-file (when (not (string-empty-p history))
                      (make-temp-file "geb-history-" nil ".org"))))
    (unwind-protect
        (progn
          (when hist-file
            (with-temp-file hist-file (insert history)))
          (let* ((raw (if hist-file
                          (geb-org--call-runtime
                           "plan" geb-org-kernel-bin dir prompt
                           geb-org-llm-base-url geb-org-llm-model hist-file)
                        (geb-org--call-runtime
                         "plan" geb-org-kernel-bin dir prompt
                         geb-org-llm-base-url geb-org-llm-model)))
                 (parsed (json-parse-string raw :object-type 'alist :array-type 'list))
                 (ok (eq (alist-get 'ok parsed) t)))
            (unless ok
              (error "geb-org-prompt failed: %s" (or (alist-get 'error parsed) raw)))
            (with-current-buffer buf
              (goto-char (point-max))
              (let* ((effects (alist-get 'inferred_effects parsed))
                     (steps-obj `((steps . ,(vconcat (alist-get 'steps parsed)))))
                     (pretty-json
                      (with-temp-buffer
                        (insert (json-encode steps-obj))
                        (json-pretty-print-buffer)
                        (buffer-string)))
                     (plan-id (format "plan-%s" (format-time-string "%Y%m%d-%H%M%S"))))
                (geb-org-insert-transaction prompt plan-id dir effects pretty-json)
                (when (buffer-file-name) (save-buffer))
                (message "geb: inserted Lean-4-verified WAITING plan (effects: %s)"
                         (string-join effects " "))))))
      (when (and hist-file (file-exists-p hist-file))
        (delete-file hist-file)))))

(defun geb-org-continue (&optional followup)
  "Continue multi-turn from the current Org session (e.g. after a rollback or answer).
Feeds all non-`:ignore:` turns + Lean 4 `disputed_assumptions` into the next `WAITING` plan."
  (interactive
   (list (read-string "Follow-up (empty to auto-continue/revise): ")))
  (let ((prompt (if (and followup (not (string-empty-p (string-trim followup))))
                    followup
                  "Continue from the previous turn: address any rollback/disputed assumptions or take the next step.")))
    (geb-org-prompt prompt (or (org-entry-get nil "GEB_WORK_DIR" t) geb-org-work-dir default-directory))))

(defun geb-org-extract-plan-at-point ()
  "Extract the JSON string from the `#+begin_src json` block in the current Org subtree."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (org-end-of-subtree t t))))
      (if (re-search-forward "^[ \t]*#\\+begin_src[ \t]+json[^\n]*\n" end t)
          (let ((body-start (point)))
            (if (re-search-forward "^[ \t]*#\\+end_src" end t)
                (string-trim (buffer-substring-no-properties body-start (match-beginning 0)))
              (error "geb-org: Unterminated #+begin_src json block")))
        (error "geb-org: No #+begin_src json block found in current Org subtree")))))

(defun geb-org--log-debug (cmd-args exit-code stdout stderr)
  "Append a structured trace entry to `*geb-debug*` when `geb-org-debug` is non-nil."
  (when geb-org-debug
    (with-current-buffer (get-buffer-create "*geb-debug*")
      (goto-char (point-max))
      (insert (format "=== [%s] exit=%d ===\ncmd: %s %s\n"
                      (format-time-string "%Y-%m-%d %H:%M:%S")
                      exit-code
                      geb-org-runtime-bin
                      (mapconcat #'prin1-to-string cmd-args " ")))
      (unless (string-empty-p (string-trim stderr))
        (insert "--- stderr ---\n" stderr (if (string-suffix-p "\n" stderr) "" "\n")))
      (unless (string-empty-p (string-trim stdout))
        (insert "--- stdout ---\n" stdout (if (string-suffix-p "\n" stdout) "" "\n")))
      (insert "\n"))))

(defun geb-org--call-runtime (&rest args)
  "Invoke `geb-org-runtime-bin` with ARGS, capturing stdout and stderr separately.
Logs full output to `*geb-debug*` when `geb-org-debug` is non-nil."
  (let ((err-file (make-temp-file "geb-stderr-")))
    (unwind-protect
        (with-temp-buffer
          (let* ((exit-code (apply #'call-process geb-org-runtime-bin nil (list t err-file) nil args))
                 (stdout (buffer-string))
                 (stderr (if (file-exists-p err-file)
                             (with-temp-buffer
                               (insert-file-contents err-file)
                               (buffer-string))
                           "")))
            (geb-org--log-debug args exit-code stdout stderr)
            (if (= exit-code 0)
                stdout
              (error "geb-runtime exited %d (see *geb-debug*): %s"
                     exit-code
                     (string-trim (if (string-empty-p (string-trim stderr)) stdout stderr))))))
      (when (file-exists-p err-file)
        (delete-file err-file)))))

(defun geb-org--append-subtree-log (heading body)
  "Append a child Org entry HEADING with BODY at the end of the current subtree."
  (save-excursion
    (org-back-to-heading t)
    (let ((level (org-current-level)))
      (org-end-of-subtree t t)
      (unless (bolp) (insert "\n"))
      (insert (format "%s %s\n%s\n" (make-string (1+ level) ?*) heading body)))))

(defun geb-org-approve-at-point ()
  "Approve and execute the `geb` plan in the current Org subtree.
The JSON block is checked by Lean 4 `geb-kernel` before Blood executes anything."
  (interactive)
  (let* ((plan-json (geb-org-extract-plan-at-point))
         (goal (save-excursion
                 (org-back-to-heading t)
                 (org-get-heading t t t t)))
         (work-dir (or (org-entry-get nil "GEB_WORK_DIR" t) geb-org-work-dir default-directory))
         (tmp (make-temp-file "geb-plan-" nil ".json")))
    (unwind-protect
        (progn
          (with-temp-file tmp (insert plan-json))
          (let* ((raw (geb-org--call-runtime
                       "exec-plan" geb-org-kernel-bin work-dir tmp
                       (or goal "") geb-org-llm-base-url geb-org-llm-model))
                 (parsed (json-parse-string raw :object-type 'alist :array-type 'list))
                 (ok (eq (alist-get 'ok parsed) t))
                 (rolled-back (eq (alist-get 'rolled_back parsed) t))
                 (summary (alist-get 'summary parsed))
                 (answer (alist-get 'answer parsed))
                 (err-obj (alist-get 'error parsed)))
            (cond
             (ok
              (save-excursion
                (org-back-to-heading t)
                (if (looking-at "^\\(\\*+ \\)WAITING ")
                    (replace-match "\\1DONE ")
                  (org-todo "DONE")))
              (geb-org--append-subtree-log
               "Execution Confirmed"
               (concat
                (format "- Summary: %s\n- Overlay: %s"
                        (or summary "ok")
                        (or (alist-get 'overlay_path parsed) ""))
                (when (and answer (not (string-empty-p (string-trim answer))))
                  (format "\n\n%s" (string-trim answer))))))
             (err-obj
              (geb-org--append-subtree-log
               "Lean 4 TypeError (Not Executed)"
               (format "#+begin_src json\n%s\n#+end_src" (string-trim raw))))
             (t
              (geb-org--append-subtree-log
               (if rolled-back "Rolled Back" "Execution Failed")
               (format "- Summary: %s\n- Overlay: %s"
                       (or summary "failed")
                       (or (alist-get 'overlay_path parsed) "")))))
            (when (buffer-file-name) (save-buffer))
            parsed))
      (when (file-exists-p tmp)
        (delete-file tmp)))))

(defun geb-org-reject-at-point (&optional reason)
  "Reject the `WAITING` `geb` plan at point without executing any effect."
  (interactive (list (read-string "Rejection reason: " "rejected by user")))
  (org-back-to-heading t)
  (org-todo "CANCELED")
  (geb-org--append-subtree-log
   "Rejected"
   (format "- Reason: %s" (or reason "rejected by user"))))

(defun geb-org-format-knowledge-org (data)
  "Format parsed `geb-runtime knowledge` alist DATA into an Org-mode document."
  (let* ((repo (or (alist-get 'repo_slug data) "unknown"))
         (wt (or (alist-get 'worktree_slug data) "unknown"))
         (head (or (alist-get 'head_sha data) "unknown"))
         (active (alist-get 'results (alist-get 'active data)))
         (stale (alist-get 'results (alist-get 'stale data)))
         (disputed (alist-get 'results (alist-get 'disputed data))))
    (with-temp-buffer
      (insert (format "#+TITLE: geb Knowledge (%s)\n" repo))
      (insert (format "#+SUBTITLE: worktree=%s head=%s\n\n" wt head))
      (insert (format "* Active Invariants (%d)\n" (length active)))
      (if (null active)
          (insert "  (none)\n")
        (dolist (row active)
          (insert (format "- [%s] *%s*: %s\n"
                          (alist-get 'id row)
                          (alist-get 'subject row)
                          (alist-get 'claim row)))))
      (insert (format "\n* Stale Invariants (%d)\n" (length stale)))
      (if (null stale)
          (insert "  (none)\n")
        (dolist (row stale)
          (insert (format "- [%s] *%s* (%s): %s (hash %s -> %s)\n"
                          (alist-get 'id row)
                          (alist-get 'subject row)
                          (alist-get 'path row)
                          (alist-get 'claim row)
                          (alist-get 'old_sha row)
                          (alist-get 'cur_sha row)))))
      (insert (format "\n* Disputed Assumptions (%d)\n" (length disputed)))
      (if (null disputed)
          (insert "  (none)\n")
        (dolist (row disputed)
          (insert (format "- [%s] plan=%s expected=%s actual=%s\n"
                          (alist-get 'assumption_id row)
                          (alist-get 'plan_id row)
                          (alist-get 'expected row)
                          (alist-get 'actual row)))))
      (buffer-string))))

(defun geb-org-knowledge (&optional work-dir)
  "Display a live Org-mode buffer of Datalog facts for WORK-DIR."
  (interactive (list (read-directory-name "Work directory: " default-directory)))
  (let* ((dir (expand-file-name (or work-dir default-directory)))
         (raw (geb-org--call-runtime "knowledge" geb-org-kernel-bin dir))
         (data (json-parse-string raw :object-type 'alist :array-type 'list))
         (doc (geb-org-format-knowledge-org data))
         (buf (get-buffer-create "*geb-knowledge*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert doc)
        (org-mode)
        (goto-char (point-min)))
      (setq buffer-read-only t))
    (pop-to-buffer buf)))

(provide 'geb-org)
;;; geb-org.el ends here
