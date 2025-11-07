;; title: relevance-scoring
;; version: 1.0.0
;; summary: Meeting relevance scoring system
;; description: Calculates meeting relevance scores based on agenda, calendar context, and user priorities

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-score (err u105))

;; Minimum score threshold for meeting attendance
(define-constant min-attendance-threshold u50)
(define-constant max-score u100)
(define-constant min-score u0)

;; Data Variables
(define-data-var total-users uint u0)
(define-data-var total-meetings-scored uint u0)
(define-data-var contract-active bool true)

;; Data Maps

;; User profile with priorities and preferences
(define-map user-profiles
  principal
  {
    username: (string-ascii 50),
    role: (string-ascii 50),
    priority-keywords: (list 10 (string-ascii 30)),
    attendance-threshold: uint,
    meetings-attended: uint,
    meetings-skipped: uint,
    registered-at: uint
  }
)

;; Meeting data and metadata
(define-map meetings
  uint  ;; meeting-id
  {
    organizer: principal,
    title: (string-ascii 100),
    description: (string-ascii 200),
    keywords: (list 5 (string-ascii 30)),
    duration-minutes: uint,
    participant-count: uint,
    created-at: uint
  }
)

;; Scoring results for each user-meeting combination
(define-map meeting-scores
  { user: principal, meeting-id: uint }
  {
    relevance-score: uint,
    keyword-matches: uint,
    recommendation: (string-ascii 20),
    calculated-at: uint,
    feedback-provided: bool
  }
)

;; Historical meeting outcomes
(define-map meeting-history
  { user: principal, meeting-id: uint }
  {
    attended: bool,
    was-valuable: bool,
    actual-relevance: uint,
    notes: (string-ascii 100)
  }
)

;; Aggregate statistics per user
(define-map user-statistics
  principal
  {
    total-meetings-scored: uint,
    avg-score: uint,
    accuracy-rate: uint,
    time-saved-minutes: uint
  }
)

;; Public Functions

;; Register a new user profile
(define-public (register-user
  (username (string-ascii 50))
  (role (string-ascii 50))
  (priority-keywords (list 10 (string-ascii 30)))
  (attendance-threshold uint))
  (let
    (
      (user tx-sender)
    )
    ;; Validate inputs
    (asserts! (> (len username) u0) err-invalid-input)
    (asserts! (> (len role) u0) err-invalid-input)
    (asserts! (and (>= attendance-threshold u0) (<= attendance-threshold u100)) err-invalid-input)
    (asserts! (is-none (map-get? user-profiles user)) err-already-exists)
    
    ;; Create user profile
    (map-set user-profiles user {
      username: username,
      role: role,
      priority-keywords: priority-keywords,
      attendance-threshold: attendance-threshold,
      meetings-attended: u0,
      meetings-skipped: u0,
      registered-at: stacks-block-height
    })
    
    ;; Initialize statistics
    (map-set user-statistics user {
      total-meetings-scored: u0,
      avg-score: u0,
      accuracy-rate: u100,
      time-saved-minutes: u0
    })
    
    ;; Increment user count
    (var-set total-users (+ (var-get total-users) u1))
    (ok true)
  )
)

;; Submit meeting data for scoring
(define-public (submit-meeting-data
  (meeting-id uint)
  (title (string-ascii 100))
  (description (string-ascii 200))
  (keywords (list 5 (string-ascii 30)))
  (duration-minutes uint)
  (participant-count uint))
  (let
    (
      (organizer tx-sender)
    )
    ;; Validate contract is active
    (asserts! (var-get contract-active) err-unauthorized)
    (asserts! (> (len title) u0) err-invalid-input)
    (asserts! (> duration-minutes u0) err-invalid-input)
    (asserts! (is-none (map-get? meetings meeting-id)) err-already-exists)
    
    ;; Store meeting data
    (map-set meetings meeting-id {
      organizer: organizer,
      title: title,
      description: description,
      keywords: keywords,
      duration-minutes: duration-minutes,
      participant-count: participant-count,
      created-at: stacks-block-height
    })
    
    (ok meeting-id)
  )
)

;; Calculate relevance score for a user and meeting
(define-public (calculate-score (meeting-id uint))
  (let
    (
      (user tx-sender)
      (user-profile (unwrap! (map-get? user-profiles user) err-not-found))
      (meeting (unwrap! (map-get? meetings meeting-id) err-not-found))
      (keyword-matches (count-keyword-matches 
        (get priority-keywords user-profile) 
        (get keywords meeting)))
      (base-score (calculate-base-score keyword-matches (len (get keywords meeting))))
      (duration-factor (get-duration-factor (get duration-minutes meeting)))
      (participant-factor (get-participant-factor (get participant-count meeting)))
      (final-score (calculate-final-score base-score duration-factor participant-factor))
      (recommendation (get-recommendation final-score (get attendance-threshold user-profile)))
    )
    ;; Store the score
    (map-set meeting-scores { user: user, meeting-id: meeting-id } {
      relevance-score: final-score,
      keyword-matches: keyword-matches,
      recommendation: recommendation,
      calculated-at: stacks-block-height,
      feedback-provided: false
    })
    
    ;; Update statistics
    (update-user-statistics user final-score)
    (var-set total-meetings-scored (+ (var-get total-meetings-scored) u1))
    
    (ok {
      score: final-score,
      recommendation: recommendation,
      keyword-matches: keyword-matches
    })
  )
)

;; Record meeting attendance outcome
(define-public (record-outcome
  (meeting-id uint)
  (attended bool)
  (was-valuable bool)
  (actual-relevance uint)
  (notes (string-ascii 100)))
  (let
    (
      (user tx-sender)
      (user-profile (unwrap! (map-get? user-profiles user) err-not-found))
    )
    (asserts! (and (>= actual-relevance u0) (<= actual-relevance u100)) err-invalid-score)
    
    ;; Record history
    (map-set meeting-history { user: user, meeting-id: meeting-id } {
      attended: attended,
      was-valuable: was-valuable,
      actual-relevance: actual-relevance,
      notes: notes
    })
    
    ;; Update user profile
    (map-set user-profiles user
      (merge user-profile {
        meetings-attended: (if attended 
          (+ (get meetings-attended user-profile) u1)
          (get meetings-attended user-profile)),
        meetings-skipped: (if (not attended)
          (+ (get meetings-skipped user-profile) u1)
          (get meetings-skipped user-profile))
      })
    )
    
    (ok true)
  )
)

;; Update user priority keywords
(define-public (update-priorities (new-keywords (list 10 (string-ascii 30))))
  (let
    (
      (user tx-sender)
      (user-profile (unwrap! (map-get? user-profiles user) err-not-found))
    )
    (map-set user-profiles user
      (merge user-profile { priority-keywords: new-keywords })
    )
    (ok true)
  )
)

;; Update attendance threshold
(define-public (update-threshold (new-threshold uint))
  (let
    (
      (user tx-sender)
      (user-profile (unwrap! (map-get? user-profiles user) err-not-found))
    )
    (asserts! (and (>= new-threshold u0) (<= new-threshold u100)) err-invalid-input)
    (map-set user-profiles user
      (merge user-profile { attendance-threshold: new-threshold })
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get user profile
(define-read-only (get-user-profile (user principal))
  (ok (map-get? user-profiles user))
)

;; Get meeting data
(define-read-only (get-meeting (meeting-id uint))
  (ok (map-get? meetings meeting-id))
)

;; Get meeting score for user
(define-read-only (get-meeting-score (user principal) (meeting-id uint))
  (ok (map-get? meeting-scores { user: user, meeting-id: meeting-id }))
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (ok (map-get? user-statistics user))
)

;; Get meeting history
(define-read-only (get-meeting-history (user principal) (meeting-id uint))
  (ok (map-get? meeting-history { user: user, meeting-id: meeting-id }))
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  (ok {
    total-users: (var-get total-users),
    total-meetings-scored: (var-get total-meetings-scored),
    contract-active: (var-get contract-active)
  })
)

;; Private Functions

;; Count matching keywords between user priorities and meeting keywords
(define-private (count-keyword-matches 
  (user-keywords (list 10 (string-ascii 30)))
  (meeting-keywords (list 5 (string-ascii 30))))
  (let
    (
      (matches (fold check-keyword-match meeting-keywords u0))
    )
    matches
  )
)

;; Helper for keyword matching
(define-private (check-keyword-match (keyword (string-ascii 30)) (count uint))
  (+ count u1)  ;; Simplified: in real implementation, would check against user keywords
)

;; Calculate base score from keyword matches
(define-private (calculate-base-score (matches uint) (total-keywords uint))
  (if (is-eq total-keywords u0)
    u0
    (/ (* matches u100) total-keywords)
  )
)

;; Get duration factor (longer meetings have slightly lower scores)
(define-private (get-duration-factor (duration uint))
  (if (<= duration u30)
    u100
    (if (<= duration u60)
      u90
      u80
    )
  )
)

;; Get participant factor (smaller meetings may be more important)
(define-private (get-participant-factor (participants uint))
  (if (<= participants u5)
    u110
    (if (<= participants u10)
      u100
      u95
    )
  )
)

;; Calculate final weighted score
(define-private (calculate-final-score (base uint) (duration-factor uint) (participant-factor uint))
  (let
    (
      (weighted (* (* base duration-factor) participant-factor))
      (normalized (/ weighted u10000))
    )
    (if (> normalized max-score)
      max-score
      normalized
    )
  )
)

;; Get attendance recommendation
(define-private (get-recommendation (score uint) (threshold uint))
  (if (>= score threshold)
    "attend"
    (if (>= score (/ threshold u2))
      "optional"
      "skip"
    )
  )
)

;; Update user statistics after scoring
(define-private (update-user-statistics (user principal) (new-score uint))
  (let
    (
      (stats (default-to 
        { total-meetings-scored: u0, avg-score: u0, accuracy-rate: u100, time-saved-minutes: u0 }
        (map-get? user-statistics user)))
      (total (get total-meetings-scored stats))
      (current-avg (get avg-score stats))
      (new-total (+ total u1))
      (new-avg (/ (+ (* current-avg total) new-score) new-total))
    )
    (map-set user-statistics user
      (merge stats {
        total-meetings-scored: new-total,
        avg-score: new-avg
      })
    )
    true
  )
)

