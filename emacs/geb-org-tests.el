;;; geb-org-tests.el --- ERT tests for geb-org.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'geb-org)

(ert-deftest geb-org-insert-and-extract-plan ()
  "Inserting a WAITING transaction subtree and extracting its JSON block round-trips."
  (with-temp-buffer
    (org-mode)
    (geb-org-insert-transaction
     "Update flake.lock"
     "plan-42"
     "/tmp/demo"
     '("ReadFS" "WriteFS" "Approval" "Observe")
     "{\"steps\":[{\"kind\":\"read_file\",\"out_ev\":\"ev1\",\"path\":\"flake.nix\"}]}")
    (goto-char (point-min))
    (should (string-match-p "^\\* WAITING Update flake\\.lock :geb:" (buffer-string)))
    (should (equal (geb-org-extract-plan-at-point)
                   "{\"steps\":[{\"kind\":\"read_file\",\"out_ev\":\"ev1\",\"path\":\"flake.nix\"}]}"))))

(ert-deftest geb-org-format-knowledge-renders-sections ()
  "Knowledge formatter renders Active, Stale, and Disputed sections cleanly."
  (let* ((sample '((repo_slug . "geb-123")
                   (worktree_slug . "geb-wt-456")
                   (head_sha . "abc123")
                   (active . ((results . (((id . "inv-1")
                                           (subject . "auth/refresh")
                                           (claim . "Hold session lock"))))))
                   (stale . ((results . nil)))
                   (disputed . ((results . (((assumption_id . "inv-2")
                                             (plan_id . "plan-9")
                                             (expected . "exit 0")
                                             (actual . "exit 1"))))))))
         (org-text (geb-org-format-knowledge-org sample)))
    (should (string-match-p "\\* Active Invariants (1)" org-text))
    (should (string-match-p "Hold session lock" org-text))
    (should (string-match-p "\\* Stale Invariants (0)" org-text))
    (should (string-match-p "\\* Disputed Assumptions (1)" org-text))
    (should (string-match-p "plan=plan-9" org-text))))

(ert-deftest geb-org-reject-marks-canceled ()
  "Rejecting a WAITING transaction marks it CANCELED and logs the reason."
  (with-temp-buffer
    (org-mode)
    (let ((org-todo-keywords '((sequence "WAITING" "DONE" "CANCELED"))))
      (org-set-regexps-and-options)
      (geb-org-insert-transaction "Risky deploy" "p-9" "/tmp/demo" '("Approval") "{\"steps\":[]}")
      (goto-char (point-min))
      (geb-org-reject-at-point "inference is busy on dgx-spark")
      (should (string-match-p "^\\* CANCELED Risky deploy" (buffer-string)))
      (should (string-match-p "inference is busy on dgx-spark" (buffer-string))))))

(ert-deftest geb-org-prompt-inserts-verified-waiting-plan ()
  "Mocking `geb-runtime plan` inserts a formatted WAITING subtree with inferred effects."
  (cl-letf (((symbol-function 'geb-org--call-runtime)
             (lambda (&rest _args)
               "{\"ok\":true,\"worktree\":\"wt-1\",\"inferred_effects\":[\"ReadFS\",\"Approval\",\"WriteFS\"],\"steps\":[{\"kind\":\"read_file\",\"out_ev\":\"ev1\",\"path\":\"flake.nix\"}]}")))
    (with-temp-buffer
      (org-mode)
      (geb-org-mode 1)
      (geb-org-prompt "Update flake.lock" "/tmp/demo")
      (goto-char (point-min))
      (should (string-match-p "^\\* WAITING Update flake\\.lock :geb:" (buffer-string)))
      (should (string-match-p ":GEB_EFFECTS: ReadFS Approval WriteFS" (buffer-string)))
      (should (string-match-p "\"kind\": \"read_file\"" (geb-org-extract-plan-at-point))))))

(ert-deftest geb-org-collect-context-skips-ignore-tag ()
  "Collecting Org session context includes normal turns and excludes :ignore: subtrees."
  (with-temp-buffer
    (org-mode)
    (insert "#+TITLE: geb session\n\n")
    (insert "* DONE First turn :geb:\n** Execution Confirmed\nAnswer 1\n\n")
    (insert "* DONE Private note :ignore:\nSecret should not be sent\n\n")
    (insert "* DONE Second turn :geb:\nAnswer 2\n")
    (let ((ctx (geb-org-collect-context)))
      (should (string-match-p "First turn" ctx))
      (should (string-match-p "Second turn" ctx))
      (should-not (string-match-p "Secret should not be sent" ctx)))))

(provide 'geb-org-tests)
;;; geb-org-tests.el ends here
