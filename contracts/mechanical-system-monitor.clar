;; mechanical-system-monitor
;; Real-time monitoring of exoskeleton joints, motors, and structural components

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-POLICY-NOT-FOUND (err u101))
(define-constant ERR-INVALID-PARAMETERS (err u102))
(define-constant ERR-CLAIM-ALREADY-EXISTS (err u103))
(define-constant ERR-INSUFFICIENT-FUNDS (err u104))
(define-constant ERR-THRESHOLD-EXCEEDED (err u105))
(define-constant ERR-DEVICE-NOT-REGISTERED (err u106))

;; System constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-COVERAGE-AMOUNT u1000000)
(define-constant MIN-COVERAGE-AMOUNT u10000)
(define-constant CLAIM-PROCESSING-FEE u1000)

;; Mechanical thresholds
(define-constant JOINT-STRESS-CRITICAL u8500)
(define-constant MOTOR-TEMP-CRITICAL u7500)
(define-constant VIBRATION-CRITICAL u300)
(define-constant WEAR-LEVEL-CRITICAL u9000)

;; Data structures
(define-map policies
  { device-id: (string-ascii 64) }
  {
    owner: principal,
    premium: uint,
    coverage-amount: uint,
    start-block: uint,
    end-block: uint,
    active: bool
  }
)

(define-map mechanical-readings
  { device-id: (string-ascii 64), timestamp: uint }
  {
    joint-stress: uint,
    motor-temperature: uint,
    vibration-level: uint,
    wear-indicators: uint,
    operational-hours: uint,
    last-maintenance: uint
  }
)

(define-map claims
  { claim-id: uint }
  {
    device-id: (string-ascii 64),
    claimant: principal,
    claim-type: (string-ascii 32),
    amount: uint,
    timestamp: uint,
    processed: bool,
    approved: bool
  }
)

(define-map device-registry
  { device-id: (string-ascii 64) }
  {
    model: (string-ascii 64),
    serial-number: (string-ascii 64),
    manufacturer: (string-ascii 64),
    installation-date: uint,
    certified: bool
  }
)

;; Global variables
(define-data-var next-claim-id uint u1)
(define-data-var total-policies uint u0)
(define-data-var total-claims-paid uint u0)
(define-data-var contract-balance uint u0)

;; Private functions
(define-private (is-authorized (caller principal))
  (or (is-eq caller CONTRACT-OWNER)
      (is-eq caller tx-sender))
)

(define-private (calculate-risk-score (joint-stress uint) (motor-temp uint) (vibration uint) (wear uint))
  (let (
    (stress-score (if (>= joint-stress JOINT-STRESS-CRITICAL) u30 u0))
    (temp-score (if (>= motor-temp MOTOR-TEMP-CRITICAL) u25 u0))
    (vibration-score (if (>= vibration VIBRATION-CRITICAL) u20 u0))
    (wear-score (if (>= wear WEAR-LEVEL-CRITICAL) u25 u0))
  )
  (+ stress-score temp-score vibration-score wear-score)
  )
)

(define-private (should-trigger-claim (risk-score uint))
  (>= risk-score u50)
)

(define-private (calculate-claim-amount (policy-coverage uint) (risk-score uint))
  (let (
    (base-amount (/ (* policy-coverage risk-score) u100))
  )
  (if (> base-amount policy-coverage)
    policy-coverage
    base-amount
  )
  )
)

;; Public functions
(define-public (register-device (device-id (string-ascii 64)) 
                               (model (string-ascii 64))
                               (serial-number (string-ascii 64))
                               (manufacturer (string-ascii 64)))
  (begin
    (asserts! (is-authorized tx-sender) ERR-NOT-AUTHORIZED)
    (map-set device-registry
      { device-id: device-id }
      {
        model: model,
        serial-number: serial-number,
        manufacturer: manufacturer,
        installation-date: stacks-block-height,
        certified: true
      }
    )
    (ok device-id)
  )
)

(define-public (create-policy (device-id (string-ascii 64))
                             (coverage-amount uint)
                             (duration-blocks uint))
  (let (
    (premium (/ (* coverage-amount u5) u100))
  )
  (begin
    (asserts! (is-some (map-get? device-registry { device-id: device-id })) ERR-DEVICE-NOT-REGISTERED)
    (asserts! (and (>= coverage-amount MIN-COVERAGE-AMOUNT)
                   (<= coverage-amount MAX-COVERAGE-AMOUNT)) ERR-INVALID-PARAMETERS)
    (asserts! (>= (stx-get-balance tx-sender) premium) ERR-INSUFFICIENT-FUNDS)
    
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    
    (map-set policies
      { device-id: device-id }
      {
        owner: tx-sender,
        premium: premium,
        coverage-amount: coverage-amount,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        active: true
      }
    )
    
    (var-set total-policies (+ (var-get total-policies) u1))
    (var-set contract-balance (+ (var-get contract-balance) premium))
    (ok device-id)
  )
  )
)

(define-public (submit-mechanical-reading (device-id (string-ascii 64))
                                        (joint-stress uint)
                                        (motor-temperature uint)
                                        (vibration-level uint)
                                        (wear-indicators uint)
                                        (operational-hours uint))
  (let (
    (policy-data (unwrap! (map-get? policies { device-id: device-id }) ERR-POLICY-NOT-FOUND))
    (risk-score (calculate-risk-score joint-stress motor-temperature vibration-level wear-indicators))
    (timestamp stacks-block-height)
  )
  (begin
    (asserts! (get active policy-data) ERR-POLICY-NOT-FOUND)
    (asserts! (<= stacks-block-height (get end-block policy-data)) ERR-POLICY-NOT-FOUND)
    
    (map-set mechanical-readings
      { device-id: device-id, timestamp: timestamp }
      {
        joint-stress: joint-stress,
        motor-temperature: motor-temperature,
        vibration-level: vibration-level,
        wear-indicators: wear-indicators,
        operational-hours: operational-hours,
        last-maintenance: timestamp
      }
    )
    
    (if (should-trigger-claim risk-score)
      (try! (process-automatic-claim device-id risk-score))
      (ok false)
    )
    
    (ok true)
  )
  )
)

(define-private (process-automatic-claim (device-id (string-ascii 64)) (risk-score uint))
  (let (
    (policy-data (unwrap! (map-get? policies { device-id: device-id }) ERR-POLICY-NOT-FOUND))
    (claim-amount (calculate-claim-amount (get coverage-amount policy-data) risk-score))
    (claim-id (var-get next-claim-id))
  )
  (begin
    (asserts! (>= (var-get contract-balance) (+ claim-amount CLAIM-PROCESSING-FEE)) ERR-INSUFFICIENT-FUNDS)
    
    (map-set claims
      { claim-id: claim-id }
      {
        device-id: device-id,
        claimant: (get owner policy-data),
        claim-type: "mechanical-failure",
        amount: claim-amount,
        timestamp: stacks-block-height,
        processed: true,
        approved: true
      }
    )
    
    (try! (as-contract (stx-transfer? claim-amount tx-sender (get owner policy-data))))
    
    (var-set next-claim-id (+ claim-id u1))
    (var-set total-claims-paid (+ (var-get total-claims-paid) claim-amount))
    (var-set contract-balance (- (var-get contract-balance) claim-amount))
    
    (map-set policies
      { device-id: device-id }
      (merge policy-data { active: false })
    )
    
    (ok claim-id)
  )
  )
)

;; Read-only functions
(define-read-only (get-policy-details (device-id (string-ascii 64)))
  (map-get? policies { device-id: device-id })
)

(define-read-only (get-latest-reading (device-id (string-ascii 64)) (timestamp uint))
  (map-get? mechanical-readings { device-id: device-id, timestamp: timestamp })
)

(define-read-only (get-claim-details (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (get-device-info (device-id (string-ascii 64)))
  (map-get? device-registry { device-id: device-id })
)

(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies),
    total-claims-paid: (var-get total-claims-paid),
    contract-balance: (var-get contract-balance),
    next-claim-id: (var-get next-claim-id)
  }
)

(define-public (emergency-shutdown (device-id (string-ascii 64)))
  (let (
    (policy-data (unwrap! (map-get? policies { device-id: device-id }) ERR-POLICY-NOT-FOUND))
  )
  (begin
    (asserts! (is-eq tx-sender (get owner policy-data)) ERR-NOT-AUTHORIZED)
    (map-set policies
      { device-id: device-id }
      (merge policy-data { active: false })
    )
    (ok true)
  )
  )
)