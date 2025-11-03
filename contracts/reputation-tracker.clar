;; Reputation Tracker Contract
;; Manages on-chain reputation scoring and credit assessment

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-input (err u104))
(define-constant err-threshold-not-met (err u105))
(define-constant err-recovery-pending (err u106))
(define-constant err-already-attested (err u107))

(define-constant score-max u850)
(define-constant score-min u300)
(define-constant base-score u500)

;; Data Variables
(define-data-var total-users uint u0)
(define-data-var total-attestations uint u0)
(define-data-var min-guardian-threshold uint u3)

;; Data Maps
(define-map user-reputation
  { user: principal }
  {
    score: uint,
    transaction-count: uint,
    total-volume: uint,
    account-age: uint,
    payment-history-score: uint,
    attestation-count: uint,
    last-updated: uint,
    defaults: uint,
    successful-loans: uint
  }
)

(define-map attestations
  { user: principal, attester: principal }
  {
    attestation-type: (string-ascii 50),
    score-impact: uint,
    timestamp: uint,
    expires-at: uint,
    verified: bool
  }
)

(define-map trusted-attesters
  { attester: principal }
  {
    name: (string-ascii 100),
    weight: uint,
    active: bool,
    attestation-count: uint
  }
)

(define-map recovery-guardians
  { user: principal }
  {
    guardians: (list 10 principal),
    threshold: uint
  }
)

(define-map recovery-requests
  { user: principal }
  {
    new-address: principal,
    approvals: (list 10 principal),
    initiated-at: uint,
    expires-at: uint,
    executed: bool
  }
)

(define-map transaction-history
  { user: principal, tx-id: uint }
  {
    amount: uint,
    timestamp: uint,
    tx-type: (string-ascii 20),
    counterparty: (optional principal)
  }
)

(define-map user-tx-count
  { user: principal }
  { count: uint }
)

(define-map credit-limits
  { user: principal }
  {
    max-limit: uint,
    current-utilization: uint,
    last-increase: uint
  }
)

;; Read-only functions
(define-read-only (get-reputation (user principal))
  (default-to
    {
      score: base-score,
      transaction-count: u0,
      total-volume: u0,
      account-age: u0,
      payment-history-score: u0,
      attestation-count: u0,
      last-updated: u0,
      defaults: u0,
      successful-loans: u0
    }
    (map-get? user-reputation { user: user })
  )
)

(define-read-only (get-credit-score (user principal))
  (get score (get-reputation user))
)

(define-read-only (get-attestation (user principal) (attester principal))
  (map-get? attestations { user: user, attester: attester })
)

(define-read-only (get-credit-limit (user principal))
  (default-to
    { max-limit: u0, current-utilization: u0, last-increase: u0 }
    (map-get? credit-limits { user: user })
  )
)

(define-read-only (is-trusted-attester (attester principal))
  (match (map-get? trusted-attesters { attester: attester })
    attester-data (get active attester-data)
    false
  )
)

(define-read-only (get-recovery-guardians (user principal))
  (map-get? recovery-guardians { user: user })
)

(define-read-only (get-platform-stats)
  {
    total-users: (var-get total-users),
    total-attestations: (var-get total-attestations),
    min-guardian-threshold: (var-get min-guardian-threshold)
  }
)

(define-read-only (calculate-credit-limit (score uint))
  (if (>= score u750)
    u100000
    (if (>= score u650)
      u50000
      (if (>= score u550)
        u25000
        (if (>= score u450)
          u10000
          u5000
        )
      )
    )
  )
)

;; Private functions
(define-private (cap-score (score uint))
  (if (> score score-max) score-max score)
)

(define-private (floor-score (score uint))
  (if (< score score-min) score-min score)
)

(define-private (update-score-from-transaction (user principal) (amount uint))
  (let
    (
      (rep-data (get-reputation user))
      (new-tx-count (+ (get transaction-count rep-data) u1))
      (new-volume (+ (get total-volume rep-data) amount))
      (score-boost (if (> new-tx-count u100) u10 u5))
      (new-score (cap-score (+ (get score rep-data) score-boost)))
    )
    (map-set user-reputation
      { user: user }
      (merge rep-data {
        score: new-score,
        transaction-count: new-tx-count,
        total-volume: new-volume,
        last-updated: stacks-block-height
      })
    )
  )
)

;; Public functions
(define-public (initialize-reputation)
  (let
    (
      (existing (map-get? user-reputation { user: tx-sender }))
    )
    (if (is-none existing)
      (begin
        (map-set user-reputation
          { user: tx-sender }
          {
            score: base-score,
            transaction-count: u0,
            total-volume: u0,
            account-age: stacks-block-height,
            payment-history-score: u0,
            attestation-count: u0,
            last-updated: stacks-block-height,
            defaults: u0,
            successful-loans: u0
          }
        )
        (var-set total-users (+ (var-get total-users) u1))
        (ok true)
      )
      (ok false)
    )
  )
)

(define-public (record-transaction (amount uint) (tx-type (string-ascii 20)) (counterparty (optional principal)))
  (let
    (
      (tx-count-data (default-to { count: u0 } (map-get? user-tx-count { user: tx-sender })))
      (tx-id (get count tx-count-data))
    )
    (map-set transaction-history
      { user: tx-sender, tx-id: tx-id }
      {
        amount: amount,
        timestamp: stacks-block-height,
        tx-type: tx-type,
        counterparty: counterparty
      }
    )
    
    (map-set user-tx-count
      { user: tx-sender }
      { count: (+ tx-id u1) }
    )
    
    (update-score-from-transaction tx-sender amount)
    (ok true)
  )
)

(define-public (submit-attestation
    (user principal)
    (attestation-type (string-ascii 50))
    (score-impact uint)
    (duration-blocks uint)
  )
  (let
    (
      (attester-data (unwrap! (map-get? trusted-attesters { attester: tx-sender }) err-unauthorized))
      (rep-data (get-reputation user))
      (weighted-impact (* score-impact (get weight attester-data)))
      (new-score (cap-score (+ (get score rep-data) weighted-impact)))
    )
    (asserts! (get active attester-data) err-unauthorized)
    (asserts! (is-none (map-get? attestations { user: user, attester: tx-sender })) err-already-attested)
    
    (map-set attestations
      { user: user, attester: tx-sender }
      {
        attestation-type: attestation-type,
        score-impact: weighted-impact,
        timestamp: stacks-block-height,
        expires-at: (+ stacks-block-height duration-blocks),
        verified: true
      }
    )
    
    (map-set user-reputation
      { user: user }
      (merge rep-data {
        score: new-score,
        attestation-count: (+ (get attestation-count rep-data) u1),
        last-updated: stacks-block-height
      })
    )
    
    (var-set total-attestations (+ (var-get total-attestations) u1))
    (ok true)
  )
)

(define-public (setup-guardians (guardians (list 10 principal)) (threshold uint))
  (begin
    (asserts! (>= threshold (var-get min-guardian-threshold)) err-threshold-not-met)
    (asserts! (<= threshold (len guardians)) err-invalid-input)
    
    (map-set recovery-guardians
      { user: tx-sender }
      {
        guardians: guardians,
        threshold: threshold
      }
    )
    (ok true)
  )
)

(define-public (initiate-recovery (old-address principal) (new-address principal))
  (let
    (
      (guardian-data (unwrap! (map-get? recovery-guardians { user: old-address }) err-not-found))
    )
    (map-set recovery-requests
      { user: old-address }
      {
        new-address: new-address,
        approvals: (list tx-sender),
        initiated-at: stacks-block-height,
        expires-at: (+ stacks-block-height u1440),
        executed: false
      }
    )
    (ok true)
  )
)

(define-public (approve-recovery (user principal))
  (let
    (
      (recovery-data (unwrap! (map-get? recovery-requests { user: user }) err-not-found))
      (guardian-data (unwrap! (map-get? recovery-guardians { user: user }) err-not-found))
      (current-approvals (get approvals recovery-data))
    )
    (asserts! (not (get executed recovery-data)) err-recovery-pending)
    (asserts! (is-some (index-of (get guardians guardian-data) tx-sender)) err-unauthorized)
    
    (map-set recovery-requests
      { user: user }
      (merge recovery-data {
        approvals: (unwrap-panic (as-max-len? (append current-approvals tx-sender) u10))
      })
    )
    (ok true)
  )
)

(define-public (record-loan-completion (user principal))
  (let
    (
      (rep-data (get-reputation user))
      (new-score (cap-score (+ (get score rep-data) u20)))
    )
    (map-set user-reputation
      { user: user }
      (merge rep-data {
        score: new-score,
        successful-loans: (+ (get successful-loans rep-data) u1),
        payment-history-score: (if (> (+ (get payment-history-score rep-data) u10) u100) u100 (+ (get payment-history-score rep-data) u10)),
        last-updated: stacks-block-height
      })
    )
    (ok true)
  )
)

(define-public (record-default (user principal) (penalty uint))
  (let
    (
      (rep-data (get-reputation user))
      (new-score (floor-score (- (get score rep-data) penalty)))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set user-reputation
      { user: user }
      (merge rep-data {
        score: new-score,
        defaults: (+ (get defaults rep-data) u1),
        last-updated: stacks-block-height
      })
    )
    (ok true)
  )
)

(define-public (add-trusted-attester (attester principal) (name (string-ascii 100)) (weight uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set trusted-attesters
      { attester: attester }
      {
        name: name,
        weight: weight,
        active: true,
        attestation-count: u0
      }
    )
    (ok true)
  )
)

(define-public (update-credit-limit (user principal))
  (let
    (
      (score (get-credit-score user))
      (new-limit (calculate-credit-limit score))
    )
    (map-set credit-limits
      { user: user }
      {
        max-limit: new-limit,
        current-utilization: u0,
        last-increase: stacks-block-height
      }
    )
    (ok new-limit)
  )
)

;; title: reputation-tracker
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

