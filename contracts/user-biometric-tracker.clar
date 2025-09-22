;; user-biometric-tracker
;; Continuous monitoring of user vitals and fatigue levels

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-USER-NOT-FOUND (err u201))
(define-constant ERR-INVALID-VITALS (err u202))
(define-constant ERR-EMERGENCY-DETECTED (err u203))
(define-constant ERR-INSUFFICIENT-FUNDS (err u204))
(define-constant ERR-POLICY-EXPIRED (err u205))

;; System constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-HEART-RATE u180)
(define-constant MIN-HEART-RATE u50)
(define-constant MAX-STRESS-LEVEL u8000)
(define-constant FATIGUE-CRITICAL u7500)

;; Coverage constants
(define-constant MAX-SAFETY-COVERAGE u500000)
(define-constant MIN-SAFETY-COVERAGE u5000)
(define-constant EMERGENCY-CLAIM-AMOUNT u50000)

;; Vital thresholds
(define-constant OXYGEN-SAT-CRITICAL u9000)
(define-constant BODY-TEMP-HIGH u3900)
(define-constant BODY-TEMP-LOW u3500)

;; Data structures
(define-map user-profiles
  { user-id: (string-ascii 64) }
  {
    principal-address: principal,
    age: uint,
    baseline-heart-rate: uint,
    registered-date: uint
  }
)

(define-map biometric-policies
  { user-id: (string-ascii 64) }
  {
    owner: principal,
    coverage-amount: uint,
    premium: uint,
    start-block: uint,
    end-block: uint,
    active: bool
  }
)

(define-map vital-readings
  { user-id: (string-ascii 64), session-id: uint }
  {
    heart-rate: uint,
    oxygen-saturation: uint,
    body-temperature: uint,
    stress-level: uint,
    fatigue-score: uint,
    timestamp: uint
  }
)

(define-map safety-claims
  { claim-id: uint }
  {
    user-id: (string-ascii 64),
    claimant: principal,
    claim-amount: uint,
    timestamp: uint,
    processed: bool
  }
)

;; Global variables
(define-data-var next-session-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-users uint u0)
(define-data-var contract-balance uint u0)

;; Private functions
(define-private (is-authorized (caller principal))
  (or (is-eq caller CONTRACT-OWNER)
      (is-eq caller tx-sender))
)

(define-private (assess-vital-risk (heart-rate uint) (oxygen-sat uint) (body-temp uint) (stress-level uint))
  (let (
    (hr-risk (if (or (> heart-rate MAX-HEART-RATE) (< heart-rate MIN-HEART-RATE)) u25 u0))
    (o2-risk (if (< oxygen-sat OXYGEN-SAT-CRITICAL) u30 u0))
    (temp-risk (if (or (> body-temp BODY-TEMP-HIGH) (< body-temp BODY-TEMP-LOW)) u20 u0))
    (stress-risk (if (> stress-level MAX-STRESS-LEVEL) u25 u0))
  )
  (+ hr-risk o2-risk temp-risk stress-risk)
  )
)

(define-private (is-emergency (risk-score uint) (fatigue-score uint))
  (or (>= risk-score u50)
      (>= fatigue-score FATIGUE-CRITICAL))
)

;; Public functions
(define-public (register-user (user-id (string-ascii 64))
                             (age uint)
                             (baseline-heart-rate uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (and (> age u0) (< age u120)) ERR-INVALID-VITALS)
    (asserts! (and (> baseline-heart-rate u40) (< baseline-heart-rate u200)) ERR-INVALID-VITALS)
    
    (map-set user-profiles
      { user-id: user-id }
      {
        principal-address: tx-sender,
        age: age,
        baseline-heart-rate: baseline-heart-rate,
        registered-date: stacks-block-height
      }
    )
    
    (var-set total-users (+ (var-get total-users) u1))
    (ok user-id)
  )
)

(define-public (create-safety-policy (user-id (string-ascii 64))
                                    (coverage-amount uint)
                                    (duration-blocks uint))
  (let (
    (premium (/ (* coverage-amount u4) u100))
  )
  (begin
    (asserts! (is-some (map-get? user-profiles { user-id: user-id })) ERR-USER-NOT-FOUND)
    (asserts! (and (>= coverage-amount MIN-SAFETY-COVERAGE)
                   (<= coverage-amount MAX-SAFETY-COVERAGE)) ERR-INVALID-VITALS)
    (asserts! (>= (stx-get-balance tx-sender) premium) ERR-INSUFFICIENT-FUNDS)
    
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    
    (map-set biometric-policies
      { user-id: user-id }
      {
        owner: tx-sender,
        coverage-amount: coverage-amount,
        premium: premium,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        active: true
      }
    )
    
    (var-set contract-balance (+ (var-get contract-balance) premium))
    (ok user-id)
  )
  )
)

(define-public (submit-vital-reading (user-id (string-ascii 64))
                                   (heart-rate uint)
                                   (oxygen-saturation uint)
                                   (body-temperature uint)
                                   (stress-level uint)
                                   (fatigue-score uint))
  (let (
    (policy-data (unwrap! (map-get? biometric-policies { user-id: user-id }) ERR-USER-NOT-FOUND))
    (session-id (var-get next-session-id))
    (risk-score (assess-vital-risk heart-rate oxygen-saturation body-temperature stress-level))
  )
  (begin
    (asserts! (get active policy-data) ERR-POLICY-EXPIRED)
    (asserts! (<= stacks-block-height (get end-block policy-data)) ERR-POLICY-EXPIRED)
    
    (map-set vital-readings
      { user-id: user-id, session-id: session-id }
      {
        heart-rate: heart-rate,
        oxygen-saturation: oxygen-saturation,
        body-temperature: body-temperature,
        stress-level: stress-level,
        fatigue-score: fatigue-score,
        timestamp: stacks-block-height
      }
    )
    
    (var-set next-session-id (+ session-id u1))
    
    (if (is-emergency risk-score fatigue-score)
      (try! (process-safety-claim user-id))
      (ok false)
    )
    
    (ok true)
  )
  )
)

(define-private (process-safety-claim (user-id (string-ascii 64)))
  (let (
    (policy-data (unwrap! (map-get? biometric-policies { user-id: user-id }) ERR-USER-NOT-FOUND))
    (claim-amount EMERGENCY-CLAIM-AMOUNT)
    (claim-id (var-get next-claim-id))
  )
  (begin
    (asserts! (>= (var-get contract-balance) claim-amount) ERR-INSUFFICIENT-FUNDS)
    
    (map-set safety-claims
      { claim-id: claim-id }
      {
        user-id: user-id,
        claimant: (get owner policy-data),
        claim-amount: claim-amount,
        timestamp: stacks-block-height,
        processed: true
      }
    )
    
    (try! (as-contract (stx-transfer? claim-amount tx-sender (get owner policy-data))))
    
    (var-set next-claim-id (+ claim-id u1))
    (var-set contract-balance (- (var-get contract-balance) claim-amount))
    
    (ok claim-id)
  )
  )
)

;; Read-only functions
(define-read-only (get-user-profile (user-id (string-ascii 64)))
  (map-get? user-profiles { user-id: user-id })
)

(define-read-only (get-safety-policy (user-id (string-ascii 64)))
  (map-get? biometric-policies { user-id: user-id })
)

(define-read-only (get-vital-reading (user-id (string-ascii 64)) (session-id uint))
  (map-get? vital-readings { user-id: user-id, session-id: session-id })
)

(define-read-only (get-safety-claim (claim-id uint))
  (map-get? safety-claims { claim-id: claim-id })
)

(define-read-only (get-system-stats)
  {
    total-users: (var-get total-users),
    next-session-id: (var-get next-session-id),
    contract-balance: (var-get contract-balance)
  }
)