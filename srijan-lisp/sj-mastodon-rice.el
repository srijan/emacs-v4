;;; sj-mastodon-rice.el --- Card layout and styling for mastodon.el  -*- lexical-binding: t -*-

;;; Commentary:

;; Visual layer for mastodon.el, loaded from the Mastodon block in
;; config.org after the package itself:
;;
;; - proportional, centred (olivetti), wrapped layout;
;; - bylines and faces that inherit from standard faces, so any theme works;
;; - each post drawn as a card (Phanpy-style, square corners), with card
;;   colours derived from the theme's background and foreground;
;; - in threads, cards indented by reply depth, an author's consecutive
;;   self-replies joined into one card with an i/n counter;
;; - a focus highlight covering the whole card at point.
;;
;; Everything hooks in through one :around advice on
;; `mastodon-tl--insert-status' and adds to what mastodon.el draws; none
;; of mastodon.el's functions are replaced.

;;; Code:

(require 'cl-lib)
(require 'map)
(require 'mastodon)
(require 'mastodon-tl)

(defgroup sj-mastodon-rice nil
  "Card layout and styling for mastodon.el."
  :group 'mastodon)

;;; Options read at render time

(setopt mastodon-tl--enable-proportional-fonts t
        ;; Left unfilled so `visual-line-mode' wraps to the olivetti
        ;; column and reflows on resize.
        mastodon-tl--no-fill-on-render t
        mastodon-toot--proportional-fonts-compose t
        ;; Off: the cards draw their own focus (`sj-mastodon--focus').
        mastodon-tl--highlight-current-toot nil)

;;; Faces

(dolist (spec '((mastodon-display-name-face
                 ((t :inherit (bold font-lock-function-name-face))))
                (mastodon-handle-face ((t :inherit shadow)))
                (mastodon-boosted-face ((t :inherit (bold font-lock-keyword-face))))
                (mastodon-boost-fave-face ((t :inherit font-lock-string-face)))
                (mastodon-cw-face ((t :inherit warning :slant italic)))))
  (face-spec-set (car spec) (cadr spec)))

;;; Layout

(defun sj-mastodon-layout ()
  "Centred, wrapped, proportional layout for mastodon buffers."
  (setq-local line-spacing 0.15
              olivetti-body-width 84)
  ;; Bylines are drawn in `default'; remap it so they match the
  ;; proportional body text.  Stats stay right-aligned (:align-to).
  (buffer-face-set 'variable-pitch)
  (visual-line-mode 1)
  (olivetti-mode 1)
  (add-hook 'post-command-hook #'sj-mastodon--focus nil t))

;; Drop the short rule drawn between a toot's byline and its stats;
;; the blank line between toots already separates them.
(setq mastodon-tl--horiz-bar "")

;; Posts as cards (Phanpy-style, square corners).  Each post is
;; inserted as "\n" (top padding) + body + byline + stats "\n",
;; followed by one empty line, which becomes the gap between cards.
;; Timelines, threads and profiles go through this function;
;; notifications do not.
(defface sj-mastodon-card-face '((t :extend t))
  "Background of a post card; colour set by `sj-mastodon-card-colors'.")
(defface sj-mastodon-card-focus-face '((t :extend t))
  "Background of the card at point; colour set by `sj-mastodon-card-colors'.")

(defun sj-mastodon--mix (a b frac)
  "Colour FRAC of the way from colour A to colour B."
  (require 'color)
  (apply #'color-rgb-to-hex
         (append (cl-mapcar (lambda (x y) (+ x (* frac (- y x))))
                            (color-name-to-rgb a) (color-name-to-rgb b))
                 '(2))))

(defun sj-mastodon-card-colors (&rest _)
  "Derive card and focused-card backgrounds from the current theme."
  (let ((bg (face-background 'default nil t))
        (fg (face-foreground 'default nil t)))
    (when (and (color-defined-p bg) (color-defined-p fg))
      (set-face-attribute 'sj-mastodon-card-face nil
                          :background (sj-mastodon--mix bg fg 0.05))
      (set-face-attribute 'sj-mastodon-card-focus-face nil
                          :background (sj-mastodon--mix bg fg 0.11))
      (when (facep 'sj-mastodon-chain-rule-face)
        (set-face-attribute 'sj-mastodon-chain-rule-face nil
                            :overline (sj-mastodon--mix bg fg 0.25))))))
(sj-mastodon-card-colors)
(add-hook 'enable-theme-functions #'sj-mastodon-card-colors)

(defvar sj-mastodon-card-pad
  (propertize " " 'display '(space :width (16)) 'face 'sj-mastodon-card-face)
  "Left padding inside a card, prepended to any existing line prefix.")
(defvar sj-mastodon-card-focus-pad
  (propertize " " 'display '(space :width (16))
              'face 'sj-mastodon-card-focus-face)
  "Left padding of the card at point.")

(defun sj-mastodon--face-string (str face)
  "Copy of STR with FACE in front of its faces; nil stays nil.
Used for thread reply bars, which carry no background of their own."
  (when str
    (let ((s (copy-sequence str)))
      (add-face-text-property 0 (length s) face nil s)
      s)))

;; Threads.  Replies arrive parent-first, so each card's depth is its
;; parent's depth + 1, shown as a left indent (capped).  A reply by
;; the same author directly under its parent joins the parent's card
;; (Phanpy-style self-thread) with a hairline and an i/n counter.
;; mastodon.el's own markers (the "replied" row and the per-line
;; reply bar) are hidden in favour of these.
(defvar sj-mastodon-indent-step 24 "Pixels of indent per reply level.")
(defvar sj-mastodon-max-depth 4 "Deepest reply level that indents further.")
(defface sj-mastodon-chain-rule-face
  '((t :inherit sj-mastodon-card-face :extend t :height 0.1))
  "Hairline between posts joined into one self-thread card.")
(sj-mastodon-card-colors)           ; now that the face above exists
(defvar-local sj-mastodon--thread-info nil
  "Hash of post id -> (DEPTH HEAD INDEX) for the current thread buffer.")
(defvar-local sj-mastodon--chains nil
  "Hash of self-thread head id -> its counter overlays, in order.")

(defun sj-mastodon--indent (depth)
  "Indent string (plain background) for reply DEPTH, or nil."
  (when (> depth 0)
    (propertize " " 'face 'default
                'display `(space :width (,(* sj-mastodon-indent-step
                                              (min depth sj-mastodon-max-depth)))))))

(defun sj-mastodon--thread-place (toot start)
  "Record TOOT, inserted at START, and return (DEPTH JOINED HEAD INDEX)."
  (unless (and sj-mastodon--thread-info
               (text-property-any (point-min) start 'sj-card t))
    ;; First card in a (re)rendered buffer: start afresh.
    (setq sj-mastodon--thread-info (make-hash-table :test #'equal)
          sj-mastodon--chains (make-hash-table :test #'equal))
    (remove-overlays (point-min) (point-max) 'sj-label t))
  (let* ((id (alist-get 'id toot))
         (parent (alist-get 'in_reply_to_id toot))
         (pinfo (and parent (gethash parent sj-mastodon--thread-info)))
         (prev (and (> start 2) (- start 2)))
         (joined (and pinfo prev
                      (equal (get-text-property prev 'item-id) parent)
                      (equal (map-nested-elt toot '(account id))
                             (map-nested-elt (get-text-property prev 'item-json)
                                             '(account id)))))
         (depth (cond (joined (nth 0 pinfo)) (pinfo (1+ (nth 0 pinfo))) (t 0)))
         (head (if joined (nth 1 pinfo) id))
         (index (if joined (1+ (nth 2 pinfo)) 1)))
    (puthash id (list depth head index) sj-mastodon--thread-info)
    (list depth joined head index)))

(defun sj-mastodon--label-refresh (ov &optional focused)
  "Redraw the self-thread counter overlay OV, lit if FOCUSED."
  (let ((text (overlay-get ov 'sj-label-text)))
    (overlay-put ov 'after-string
                 (and text
                      (propertize (concat "  " text) 'face
                                  (list 'shadow (if focused
                                                    'sj-mastodon-card-focus-face
                                                  'sj-mastodon-card-face)))))))

(defun sj-mastodon--chain-add (head start card-end)
  "Add a counter for the post START..CARD-END to self-thread HEAD."
  (let ((pos (save-excursion        ; end of the author line
               (goto-char (1- card-end))
               (search-backward "\n" start t))))
    (when pos
      (let ((ov (make-overlay pos pos))
            (ovs (gethash head sj-mastodon--chains)))
        (overlay-put ov 'sj-label t)
        (setq ovs (append ovs (list ov)))
        (puthash head ovs sj-mastodon--chains)
        (when (cdr ovs)
          (let ((n (length ovs)) (i 0))
            (dolist (o ovs)
              (setq i (1+ i))
              (overlay-put o 'sj-label-text (format "%d/%d" i n))
              (sj-mastodon--label-refresh o))))))))

(defun sj-mastodon--cardify (start end &optional toot thread)
  "Style the post inserted between START and END as a card.
TOOT and THREAD are as for `mastodon-tl--insert-status'."
  (when (and (< (1+ start) end) (eq (char-before end) ?\n))
    (let* ((inhibit-read-only t)
           (card-end (1- end))      ; the last newline is the gap
           (place (and thread toot (sj-mastodon--thread-place toot start)))
           (depth (or (nth 0 place) 0))
           (indent (sj-mastodon--indent depth))
           (bar (and thread (mastodon-tl--symbol 'reply-bar))))
      ;; mastodon.el puts an explicit `default' face on parts of the
      ;; byline; its background would punch holes in the card.
      (let ((pos start))
        (while (< pos card-end)
          (let ((next (next-single-property-change pos 'face nil card-end))
                (face (get-text-property pos 'face)))
            (cond ((eq face 'default)
                   (put-text-property pos next 'face nil))
                  ((and (consp face) (memq 'default face))
                   (put-text-property pos next 'face (remq 'default face))))
            (setq pos next))))
      (put-text-property start card-end 'sj-card t)
      (add-face-text-property start card-end 'sj-mastodon-card-face t)
      ;; Thinner top padding row.
      (add-face-text-property start (1+ start) '(:height 0.6))
      ;; In threads, hide mastodon.el's "replied" row near the top.
      (when thread
        (save-excursion
          (goto-char start)
          (when (search-forward (concat (mastodon-tl--symbol 'replied) "\n")
                                (min card-end
                                     (save-excursion (forward-line 3) (point)))
                                t)
            (put-text-property (match-beginning 0) (match-end 0)
                               'invisible t))))
      ;; Prefix: [indent] pad [existing prefix].  The thread reply bar
      ;; is dropped; quote bars (`mastodon-quote') are kept.
      (let ((pos start))
        (while (< pos card-end)
          (let ((next (next-single-property-change
                       pos 'line-prefix nil card-end)))
            (dolist (prop '(line-prefix wrap-prefix))
              (let ((old (get-text-property pos prop)))
                (when (and bar (equal old bar)
                           (not (get-text-property pos 'mastodon-quote)))
                  (setq old nil))
                (put-text-property
                 pos next prop
                 (concat indent sj-mastodon-card-pad
                         (sj-mastodon--face-string
                          old 'sj-mastodon-card-face)))))
            (put-text-property pos next 'sj-prefix-skip (if indent 2 1))
            (setq pos next))))
      ;; Bottom padding under the stats line, in the card colour.
      (put-text-property (1- card-end) card-end 'line-spacing 0.6)
      ;; The gap between cards.
      (add-text-properties card-end end
                           '(face (:height 0.7) line-spacing 0))
      (when place
        (pcase-let ((`(,_ ,joined ,head ,_) place))
          ;; A self-reply turns the gap above it into a hairline
          ;; inside the parent's card.
          (when joined
            (let ((pre (concat indent sj-mastodon-card-pad)))
              (add-text-properties (1- start) start
                                   (list 'face 'sj-mastodon-chain-rule-face
                                         'line-prefix pre 'wrap-prefix pre
                                         'line-spacing 0))))
          (sj-mastodon--chain-add head start card-end))))))

(define-advice mastodon-tl--insert-status
    (:around (fn toot body &optional detailed thread domain unfolded
                 no-byline cw) sj-card)
  "Draw each inserted post as a card."
  (let ((start (point)))
    (funcall fn toot body detailed thread domain unfolded no-byline cw)
    (unless no-byline
      (sj-mastodon--cardify start (point) toot thread))))

;; Focus: mastodon.el's own highlight (`cursor-face') colours only
;; the text, leaving the padding prefix unlit.  Overlays win over text
;; properties for `line-prefix' too, so one overlay per prefix run
;; lights the whole card, keeping indent and quote bars around the pad.
(defvar-local sj-mastodon--focus-overlays nil)
(defvar-local sj-mastodon--focus-labels nil)

(defun sj-mastodon--card-bounds (pos)
  "Return (START . END) of the card at POS, or nil."
  (when (and (< pos (point-max)) (get-text-property pos 'sj-card))
    (cons (if (and (> pos (point-min)) (get-text-property (1- pos) 'sj-card))
              (previous-single-property-change pos 'sj-card nil (point-min))
            pos)
          (next-single-property-change pos 'sj-card nil (point-max)))))

(defun sj-mastodon--focus ()
  "Light up the card at point."
  (let ((bounds (sj-mastodon--card-bounds (point)))
        (cur (car sj-mastodon--focus-overlays)))
    (unless (and bounds cur (overlay-buffer cur)
                 (= (overlay-start cur) (car bounds)))
      (mapc #'delete-overlay sj-mastodon--focus-overlays)
      (setq sj-mastodon--focus-overlays nil)
      (dolist (o sj-mastodon--focus-labels)
        (when (overlay-buffer o) (sj-mastodon--label-refresh o)))
      (setq sj-mastodon--focus-labels nil)
      (when bounds
        (let ((pos (car bounds)) (end (cdr bounds)) ovs)
          (while (< pos end)
            (let ((next (next-single-property-change
                         pos 'line-prefix nil end))
                  (skip (or (get-text-property pos 'sj-prefix-skip) 1))
                  (ov nil))
              (setq ov (make-overlay pos next))
              (overlay-put ov 'face 'sj-mastodon-card-focus-face)
              (overlay-put ov 'evaporate t)
              (dolist (prop '(line-prefix wrap-prefix))
                (let ((old (or (get-text-property pos prop) "")))
                  (overlay-put ov prop
                               (concat (substring old 0 (min (1- skip) (length old)))
                                       sj-mastodon-card-focus-pad
                                       (and (> (length old) skip)
                                            (sj-mastodon--face-string
                                             (substring old skip)
                                             'sj-mastodon-card-focus-face))))))
              (push ov ovs)
              (setq pos next)))
          ;; Car is the first overlay, used for the cheap check above.
          (setq sj-mastodon--focus-overlays (nreverse ovs))
          (dolist (o (overlays-in (car bounds) end))
            (when (overlay-get o 'sj-label)
              (sj-mastodon--label-refresh o t)
              (push o sj-mastodon--focus-labels))))))))

(add-hook 'mastodon-mode-hook #'sj-mastodon-layout)

(provide 'sj-mastodon-rice)
;;; sj-mastodon-rice.el ends here
