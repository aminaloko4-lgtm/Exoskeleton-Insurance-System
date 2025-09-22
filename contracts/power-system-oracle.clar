;; power-system-oracle
;; Battery performance monitoring and power consumption optimization

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-POWER-SYSTEM-NOT-FOUND (err u301))
(define-constant ERR-INVALID-READINGS (err u302))
(define-constant ERR-BATTERY-FAILURE (err u303))
(define-constant ERR-INSUFFICIENT-FUNDS (err u304))
(define-constant ERR-POLICY-INACTIVE (err u305))

;; System constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-BATTERY-CAPACITY u2000)
(define-constant CRITICAL-BATTERY-HEALTH u7000)
(define-constant MAX-CHARGING-CYCLES u1000)
(define-constant EFFICIENCY-THRESHOLD u8500)
(define-constant TEMPERATURE-CRITICAL u6000)

;; Coverage constants
(define-constant MAX-POWER-COVERAGE u800000)
(define-constant MIN-POWER-COVERAGE u8000)
(define-constant BATTERY-REPLACEMENT-COST u100000)

;; Power thresholds
(define-constant CURRENT-SPIKE-THRESHOLD u2000)

;; Data structures
(define-map power-systems
  { system-id: (string-ascii 64) }
  {
    owner: principal,
    battery-type: (string-ascii 32),
    rated-capacity: uint,
    rated-voltage: uint,
    installation-date: uint,
    certified: bool
  }
)

(define-map power-policies
  { system-id: (string-ascii 64) }
  {
    owner: principal,
    coverage-amount: uint,
    premium: uint,
    start-block: uint,
    end-block: uint,
    active: bool
  }
)

(define-map power-readings
  { system-id: (string-ascii 64), reading-id: uint }
  {
    battery-capacity: uint,
    battery-health: uint,
    charging-cycles: uint,
    voltage: uint,
    current: uint,
    temperature: uint,
    efficiency-rating: uint,
    timestamp: uint
  }
)

(define-map power-claims
  { claim-id: uint }
  {
    system-id: (string-ascii 64),
    claimant: principal,
    claim-type: (string-ascii 32),
    claim-amount: uint,
    timestamp: uint,
    processed: bool
  }
)

;; Global variables
(define-data-var next-reading-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-systems uint u0)
(define-data-var contract-balance uint u0)

;; Private functions
(define-private (is-authorized (caller principal))
  (or (is-eq caller CONTRACT-OWNER)
      (is-eq caller tx-sender))
)

(define-private (calculate-battery-score (capacity uint) (health uint) (cycles uint) (temp uint))
  (let (
    (capacity-score (if (< capacity MIN-BATTERY-CAPACITY) u0 (/ capacity u100)))
    (health-score (if (< health CRITICAL-BATTERY-HEALTH) u0 (/ health u100)))
    (cycle-score (if (> cycles MAX-CHARGING-CYCLES) u0 (- u100 (/ (* cycles u100) MAX-CHARGING-CYCLES))))
    (temp-score (if (> temp TEMPERATURE-CRITICAL) u0 (- u100 (/ (* temp u100) TEMPERATURE-CRITICAL))))
  )
  (/ (+ capacity-score health-score cycle-score temp-score) u4)
  )
)

(define-private (detect-power-failure (voltage uint) (current uint) (efficiency uint) (battery-score uint))
  (or (< efficiency EFFICIENCY-THRESHOLD)
      (< battery-score u50)
      (> current CURRENT-SPIKE-THRESHOLD))
)

(define-private (calculate-power-claim (coverage-amount uint) (failure-severity uint))
  (let (
    (base-claim (/ (* coverage-amount failure-severity) u100))
  )
  (if (> base-claim coverage-amount)
    coverage-amount
    (if (< base-claim u5000) u5000 base-claim)
  )
  )
)

;; Public functions
(define-public (register-power-system (system-id (string-ascii 64))
                                     (battery-type (string-ascii 32))
                                     (rated-capacity uint)
                                     (rated-voltage uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (and (> rated-capacity u0) (> rated-voltage u0)) ERR-INVALID-READINGS)
    
    (map-set power-systems
      { system-id: system-id }
      {
        owner: tx-sender,
        battery-type: battery-type,
        rated-capacity: rated-capacity,
        rated-voltage: rated-voltage,
        installation-date: stacks-block-height,
        certified: true
      }
    )
    
    (var-set total-systems (+ (var-get total-systems) u1))
    (ok system-id)
  )
)

(define-public (create-power-policy (system-id (string-ascii 64))
                                   (coverage-amount uint)
                                   (duration-blocks uint))
  (let (
    (base-premium (/ (* coverage-amount u3) u100))
  )
  (begin
    (asserts! (is-some (map-get? power-systems { system-id: system-id })) ERR-POWER-SYSTEM-NOT-FOUND)
    (asserts! (and (>= coverage-amount MIN-POWER-COVERAGE)
                   (<= coverage-amount MAX-POWER-COVERAGE)) ERR-INVALID-READINGS)
    (asserts! (>= (stx-get-balance tx-sender) base-premium) ERR-INSUFFICIENT-FUNDS)
    
    (try! (stx-transfer? base-premium tx-sender (as-contract tx-sender)))
    
    (map-set power-policies
      { system-id: system-id }
      {
        owner: tx-sender,
        coverage-amount: coverage-amount,
        premium: base-premium,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        active: true
      }
    )
    
    (var-set contract-balance (+ (var-get contract-balance) base-premium))
    (ok system-id)
  )
  )
)

(define-public (submit-power-reading (system-id (string-ascii 64))
                                    (battery-capacity uint)
                                    (battery-health uint)
                                    (charging-cycles uint)
                                    (voltage uint)
                                    (current uint)
                                    (temperature uint)
                                    (efficiency-rating uint))
  (let (
    (policy-data (unwrap! (map-get? power-policies { system-id: system-id }) ERR-POWER-SYSTEM-NOT-FOUND))
    (reading-id (var-get next-reading-id))
    (battery-score (calculate-battery-score battery-capacity battery-health charging-cycles temperature))
  )
  (begin
    (asserts! (get active policy-data) ERR-POLICY-INACTIVE)
    (asserts! (<= stacks-block-height (get end-block policy-data)) ERR-POLICY-INACTIVE)
    
    (map-set power-readings
      { system-id: system-id, reading-id: reading-id }
      {
        battery-capacity: battery-capacity,
        battery-health: battery-health,
        charging-cycles: charging-cycles,
        voltage: voltage,
        current: current,
        temperature: temperature,
        efficiency-rating: efficiency-rating,
        timestamp: stacks-block-height
      }
    )
    
    (if (detect-power-failure voltage current efficiency-rating battery-score)
      (try! (process-power-failure system-id battery-score efficiency-rating))
      (ok false)
    )
    
    (var-set next-reading-id (+ reading-id u1))
    (ok true)
  )
  )
)

(define-private (process-power-failure (system-id (string-ascii 64)) (battery-score uint) (efficiency uint))
  (let (
    (policy-data (unwrap! (map-get? power-policies { system-id: system-id }) ERR-POWER-SYSTEM-NOT-FOUND))
    (failure-severity (if (< battery-score u30) u80 (if (< efficiency u7000) u60 u40)))
    (claim-amount (calculate-power-claim (get coverage-amount policy-data) failure-severity))
    (claim-id (var-get next-claim-id))
  )
  (begin
    (asserts! (>= (var-get contract-balance) claim-amount) ERR-INSUFFICIENT-FUNDS)
    
    (map-set power-claims
      { claim-id: claim-id }
      {
        system-id: system-id,
        claimant: (get owner policy-data),
        claim-type: "power-failure",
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
(define-read-only (get-power-system (system-id (string-ascii 64)))
  (map-get? power-systems { system-id: system-id })
)

(define-read-only (get-power-policy (system-id (string-ascii 64)))
  (map-get? power-policies { system-id: system-id })
)

(define-read-only (get-power-reading (system-id (string-ascii 64)) (reading-id uint))
  (map-get? power-readings { system-id: system-id, reading-id: reading-id })
)

(define-read-only (get-power-claim (claim-id uint))
  (map-get? power-claims { claim-id: claim-id })
)

(define-read-only (get-system-statistics)
  {
    total-systems: (var-get total-systems),
    contract-balance: (var-get contract-balance),
    next-reading-id: (var-get next-reading-id),
    next-claim-id: (var-get next-claim-id)
  }
)