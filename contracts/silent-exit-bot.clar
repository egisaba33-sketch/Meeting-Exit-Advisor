;; title: silent-exit-bot
;; version: 1.0.0
;; summary: Automated graceful meeting exit system
;; description: Manages meeting exits by posting summary requests and setting up async follow-up paths

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-already-exists (err u204))
(define-constant err-invalid-status (err u205))
(define-constant err-meeting-ended (err u206))

;; Exit request statuses
(define-constant status-pending "pending")
(define-constant status-processing "processing")
(define-constant status-completed "completed")
(define-constant status-failed "failed")

;; Follow-up channel types
(define-constant channel-email "email")
(define-constant channel-slack "slack")
(define-constant channel-async "async-doc")

;; Data Variables
(define-data-var total-exit-requests uint u0)
(define-data-var total-summaries-sent uint u0)
(define-data-var total-notifications-sent uint u0)
(define-data-var bot-active bool true)

;; Data Maps

;; User preferences for exit notifications
(define-map user-preferences
  principal
  {
    notification-channel: (string-ascii 20),
    auto-request-summary: bool,
    notify-organizer: bool,
    exit-message-template: (string-ascii 150),
    registered-at: uint
  }
)

;; Exit request tracking
(define-map exit-requests
  uint  ;; request-id
  {
    user: principal,
    meeting-id: uint,
    meeting-title: (string-ascii 100),
    organizer: principal,
    exit-time: uint,
    reason: (string-ascii 100),
    status: (string-ascii 20),
    created-at: uint
  }
)

;; Summary request tracking
(define-map summary-requests
  uint  ;; request-id
  {
    meeting-id: uint,
    requester: principal,
    organizer: principal,
    request-message: (string-ascii 200),
    status: (string-ascii 20),
    summary-delivered: bool,
    requested-at: uint
  }
)

;; Follow-up channel configuration
(define-map followup-channels
  { user: principal, meeting-id: uint }
  {
    channel-type: (string-ascii 20),
    channel-address: (string-ascii 100),
    auto-subscribe: bool,
    notification-sent: bool,
    setup-at: uint
  }
)

;; Organizer notifications
(define-map organizer-notifications
  uint  ;; notification-id
  {
    organizer: principal,
    meeting-id: uint,
    exiting-user: principal,
    notification-text: (string-ascii 200),
    delivered: bool,
    sent-at: uint
  }
)

;; Action item tracking from meetings
(define-map action-items
  uint  ;; action-id
  {
    meeting-id: uint,
    assigned-to: principal,
    description: (string-ascii 150),
    priority: uint,
    completed: bool,
    due-block: uint,
    created-at: uint
  }
)

;; Meeting exit statistics per user
(define-map user-exit-stats
  principal
  {
    total-exits: uint,
    successful-exits: uint,
    summaries-received: uint,
    time-saved-hours: uint
  }
)

;; Public Functions

;; Register user preferences for exit handling
(define-public (register-preferences
  (notification-channel (string-ascii 20))
  (auto-request-summary bool)
  (notify-organizer bool)
  (exit-message-template (string-ascii 150)))
  (let
    (
      (user tx-sender)
    )
    ;; Validate inputs
    (asserts! (> (len notification-channel) u0) err-invalid-input)
    (asserts! (> (len exit-message-template) u0) err-invalid-input)
    
    ;; Set preferences
    (map-set user-preferences user {
      notification-channel: notification-channel,
      auto-request-summary: auto-request-summary,
      notify-organizer: notify-organizer,
      exit-message-template: exit-message-template,
      registered-at: stacks-block-height
    })
    
    ;; Initialize stats if needed
    (if (is-none (map-get? user-exit-stats user))
      (map-set user-exit-stats user {
        total-exits: u0,
        successful-exits: u0,
        summaries-received: u0,
        time-saved-hours: u0
      })
      true
    )
    
    (ok true)
  )
)

;; Request a graceful exit from a meeting
(define-public (request-exit
  (meeting-id uint)
  (meeting-title (string-ascii 100))
  (organizer principal)
  (reason (string-ascii 100)))
  (let
    (
      (user tx-sender)
      (request-id (+ (var-get total-exit-requests) u1))
      (prefs (unwrap! (map-get? user-preferences user) err-not-found))
    )
    ;; Validate bot is active
    (asserts! (var-get bot-active) err-unauthorized)
    (asserts! (> (len meeting-title) u0) err-invalid-input)
    (asserts! (> (len reason) u0) err-invalid-input)
    
    ;; Create exit request
    (map-set exit-requests request-id {
      user: user,
      meeting-id: meeting-id,
      meeting-title: meeting-title,
      organizer: organizer,
      exit-time: stacks-block-height,
      reason: reason,
      status: status-pending,
      created-at: stacks-block-height
    })
    
    ;; Auto-request summary if enabled
    (if (get auto-request-summary prefs)
      (begin
        (unwrap-panic (generate-summary-request meeting-id organizer))
        true)
      true
    )
    
    ;; Notify organizer if enabled
    (if (get notify-organizer prefs)
      (begin
        (unwrap-panic (notify-organizer-internal meeting-id organizer user))
        true)
      true
    )
    
    ;; Update statistics
    (update-exit-stats user)
    (var-set total-exit-requests request-id)
    
    (ok request-id)
  )
)

;; Generate a summary request for the meeting
(define-public (generate-summary-request
  (meeting-id uint)
  (organizer principal))
  (let
    (
      (requester tx-sender)
      (request-id (+ (var-get total-summaries-sent) u1))
      (message "Please share meeting summary and key decisions via async channel")
    )
    ;; Create summary request
    (map-set summary-requests request-id {
      meeting-id: meeting-id,
      requester: requester,
      organizer: organizer,
      request-message: message,
      status: status-pending,
      summary-delivered: false,
      requested-at: stacks-block-height
    })
    
    (var-set total-summaries-sent request-id)
    (ok request-id)
  )
)

;; Setup async follow-up channel
(define-public (setup-async-followup
  (meeting-id uint)
  (channel-type (string-ascii 20))
  (channel-address (string-ascii 100))
  (auto-subscribe bool))
  (let
    (
      (user tx-sender)
    )
    ;; Validate inputs
    (asserts! (> (len channel-type) u0) err-invalid-input)
    (asserts! (> (len channel-address) u0) err-invalid-input)
    
    ;; Setup follow-up channel
    (map-set followup-channels { user: user, meeting-id: meeting-id } {
      channel-type: channel-type,
      channel-address: channel-address,
      auto-subscribe: auto-subscribe,
      notification-sent: false,
      setup-at: stacks-block-height
    })
    
    (ok true)
  )
)

;; Mark summary as delivered
(define-public (mark-summary-delivered (request-id uint))
  (let
    (
      (request (unwrap! (map-get? summary-requests request-id) err-not-found))
    )
    ;; Only organizer or requester can mark as delivered
    (asserts! (or 
      (is-eq tx-sender (get organizer request))
      (is-eq tx-sender (get requester request))) err-unauthorized)
    
    ;; Update request
    (map-set summary-requests request-id
      (merge request {
        summary-delivered: true,
        status: status-completed
      })
    )
    
    ;; Update user stats
    (let
      (
        (requester-stats (default-to
          { total-exits: u0, successful-exits: u0, summaries-received: u0, time-saved-hours: u0 }
          (map-get? user-exit-stats (get requester request))))
      )
      (map-set user-exit-stats (get requester request)
        (merge requester-stats {
          summaries-received: (+ (get summaries-received requester-stats) u1)
        })
      )
    )
    
    (ok true)
  )
)

;; Add action item from meeting
(define-public (add-action-item
  (action-id uint)
  (meeting-id uint)
  (assigned-to principal)
  (description (string-ascii 150))
  (priority uint)
  (due-block uint))
  (begin
    ;; Validate inputs
    (asserts! (> (len description) u0) err-invalid-input)
    (asserts! (<= priority u5) err-invalid-input)
    (asserts! (is-none (map-get? action-items action-id)) err-already-exists)
    
    ;; Create action item
    (map-set action-items action-id {
      meeting-id: meeting-id,
      assigned-to: assigned-to,
      description: description,
      priority: priority,
      completed: false,
      due-block: due-block,
      created-at: stacks-block-height
    })
    
    (ok action-id)
  )
)

;; Mark action item as completed
(define-public (complete-action-item (action-id uint))
  (let
    (
      (action (unwrap! (map-get? action-items action-id) err-not-found))
    )
    ;; Only assigned user can complete
    (asserts! (is-eq tx-sender (get assigned-to action)) err-unauthorized)
    
    (map-set action-items action-id
      (merge action { completed: true })
    )
    
    (ok true)
  )
)

;; Update exit request status
(define-public (update-exit-status (request-id uint) (new-status (string-ascii 20)))
  (let
    (
      (request (unwrap! (map-get? exit-requests request-id) err-not-found))
    )
    ;; Only user who requested can update
    (asserts! (is-eq tx-sender (get user request)) err-unauthorized)
    
    (map-set exit-requests request-id
      (merge request { status: new-status })
    )
    
    (ok true)
  )
)

;; Read-Only Functions

;; Get user preferences
(define-read-only (get-user-preferences (user principal))
  (ok (map-get? user-preferences user))
)

;; Get exit request details
(define-read-only (get-exit-request (request-id uint))
  (ok (map-get? exit-requests request-id))
)

;; Get summary request details
(define-read-only (get-summary-request (request-id uint))
  (ok (map-get? summary-requests request-id))
)

;; Get follow-up channel info
(define-read-only (get-followup-channel (user principal) (meeting-id uint))
  (ok (map-get? followup-channels { user: user, meeting-id: meeting-id }))
)

;; Get action item details
(define-read-only (get-action-item (action-id uint))
  (ok (map-get? action-items action-id))
)

;; Get user exit statistics
(define-read-only (get-user-exit-statistics (user principal))
  (ok (map-get? user-exit-stats user))
)

;; Get organizer notification
(define-read-only (get-organizer-notification (notification-id uint))
  (ok (map-get? organizer-notifications notification-id))
)

;; Get bot statistics
(define-read-only (get-bot-stats)
  (ok {
    total-exit-requests: (var-get total-exit-requests),
    total-summaries-sent: (var-get total-summaries-sent),
    total-notifications-sent: (var-get total-notifications-sent),
    bot-active: (var-get bot-active)
  })
)

;; Private Functions

;; Internal function to notify organizer
(define-private (notify-organizer-internal
  (meeting-id uint)
  (organizer principal)
  (exiting-user principal))
  (let
    (
      (notification-id (+ (var-get total-notifications-sent) u1))
      (notification-text "A participant has exited the meeting and requested async follow-up")
    )
    ;; Create notification
    (map-set organizer-notifications notification-id {
      organizer: organizer,
      meeting-id: meeting-id,
      exiting-user: exiting-user,
      notification-text: notification-text,
      delivered: false,
      sent-at: stacks-block-height
    })
    
    (var-set total-notifications-sent notification-id)
    (ok notification-id)
  )
)

;; Update user exit statistics
(define-private (update-exit-stats (user principal))
  (let
    (
      (stats (default-to
        { total-exits: u0, successful-exits: u0, summaries-received: u0, time-saved-hours: u0 }
        (map-get? user-exit-stats user)))
    )
    (map-set user-exit-stats user
      (merge stats {
        total-exits: (+ (get total-exits stats) u1),
        successful-exits: (+ (get successful-exits stats) u1)
      })
    )
    true
  )
)

;; Calculate time saved from exits (estimated)
(define-private (calculate-time-saved (meeting-duration uint) (exit-time uint))
  (if (> meeting-duration exit-time)
    (- meeting-duration exit-time)
    u0
  )
)

;; Validate exit request is still active
(define-private (is-exit-valid (request-id uint))
  (match (map-get? exit-requests request-id)
    request (not (is-eq (get status request) status-failed))
    false
  )
)

;; Check if summary was requested for meeting
(define-private (has-summary-request (meeting-id uint) (user principal))
  (is-some (map-get? summary-requests meeting-id))
)

