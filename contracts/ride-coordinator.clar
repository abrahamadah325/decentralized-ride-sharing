;; Decentralized Ride Sharing - Ride Coordinator Contract
;; Match drivers with passengers, handle automatic payments, manage driver ratings,
;; calculate dynamic pricing, and resolve disputes through community governance

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_INVALID_AMOUNT (err u102))
(define-constant ERR_ALREADY_EXISTS (err u103))
(define-constant ERR_INVALID_STATUS (err u104))
(define-constant ERR_INSUFFICIENT_FUNDS (err u105))
(define-constant ERR_RIDE_COMPLETED (err u106))
(define-constant ERR_INVALID_RATING (err u107))
(define-constant ERR_DISPUTE_EXISTS (err u108))

;; Platform fee (2% = 200 basis points)
(define-constant PLATFORM_FEE_BASIS_POINTS u200)

;; Minimum stake for drivers (10 STX)
(define-constant MIN_DRIVER_STAKE u10000000)

;; Rating scale (1-5)
(define-constant MIN_RATING u1)
(define-constant MAX_RATING u5)

;; ===== DATA STRUCTURES =====

;; Driver profiles with verification and reputation data
(define-map drivers
  { driver: principal }
  {
    stake: uint,
    total-rides: uint,
    completed-rides: uint,
    total-earnings: uint,
    rating-sum: uint,
    rating-count: uint,
    is-active: bool,
    license-verified: bool,
    registration-block: uint
  }
)

;; Passenger profiles and ride history
(define-map passengers
  { passenger: principal }
  {
    total-rides: uint,
    total-spent: uint,
    rating-sum: uint,
    rating-count: uint,
    registration-block: uint
  }
)

;; Individual ride data with full lifecycle tracking
(define-map rides
  { ride-id: uint }
  {
    passenger: principal,
    driver: (optional principal),
    pickup-location: (string-ascii 100),
    destination: (string-ascii 100),
    fare-amount: uint,
    status: (string-ascii 20), ;; "requested", "matched", "in-progress", "completed", "cancelled", "disputed"
    created-block: uint,
    matched-block: (optional uint),
    completed-block: (optional uint),
    passenger-rating: (optional uint),
    driver-rating: (optional uint),
    dispute-id: (optional uint)
  }
)

;; Dispute resolution system
(define-map disputes
  { dispute-id: uint }
  {
    ride-id: uint,
    complainant: principal,
    respondent: principal,
    reason: (string-ascii 200),
    status: (string-ascii 20), ;; "open", "resolved", "escalated"
    resolution: (optional (string-ascii 200)),
    created-block: uint,
    resolved-block: (optional uint),
    refund-amount: uint
  }
)

;; Platform statistics and metrics
(define-map platform-stats
  { key: (string-ascii 20) }
  { value: uint }
)

;; ===== DATA VARIABLES =====
(define-data-var next-ride-id uint u1)
(define-data-var next-dispute-id uint u1)
(define-data-var platform-revenue uint u0)
(define-data-var total-rides uint u0)
(define-data-var active-drivers uint u0)
(define-data-var active-passengers uint u0)

;; ===== PRIVATE FUNCTIONS =====

;; Calculate platform fee from ride fare
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM_FEE_BASIS_POINTS) u10000)
)

;; Calculate driver payout after platform fee
(define-private (calculate-driver-payout (amount uint))
  (- amount (calculate-platform-fee amount))
)

;; Get average rating from sum and count
(define-private (get-average-rating (rating-sum uint) (rating-count uint))
  (if (is-eq rating-count u0)
    u0
    (/ rating-sum rating-count)
  )
)

;; Update platform statistics
(define-private (update-platform-stat (key (string-ascii 20)) (value uint))
  (map-set platform-stats { key: key } { value: value })
)

;; ===== PUBLIC FUNCTIONS =====

;; Driver registration with stake requirement
(define-public (register-driver (license-hash (string-ascii 64)))
  (let (
    (caller tx-sender)
    (stake-amount (stx-get-balance caller))
  )
    (asserts! (>= stake-amount MIN_DRIVER_STAKE) ERR_INSUFFICIENT_FUNDS)
    (asserts! (is-none (map-get? drivers { driver: caller })) ERR_ALREADY_EXISTS)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? MIN_DRIVER_STAKE caller (as-contract tx-sender)))
    
    ;; Create driver profile
    (map-set drivers
      { driver: caller }
      {
        stake: MIN_DRIVER_STAKE,
        total-rides: u0,
        completed-rides: u0,
        total-earnings: u0,
        rating-sum: u0,
        rating-count: u0,
        is-active: true,
        license-verified: false, ;; Would be verified through oracle in production
        registration-block: stacks-block-height
      }
    )
    
    ;; Update active driver count
    (var-set active-drivers (+ (var-get active-drivers) u1))
    
    (ok "Driver registered successfully")
  )
)

;; Passenger registration
(define-public (register-passenger)
  (let (
    (caller tx-sender)
  )
    (asserts! (is-none (map-get? passengers { passenger: caller })) ERR_ALREADY_EXISTS)
    
    ;; Create passenger profile
    (map-set passengers
      { passenger: caller }
      {
        total-rides: u0,
        total-spent: u0,
        rating-sum: u0,
        rating-count: u0,
        registration-block: stacks-block-height
      }
    )
    
    ;; Update active passenger count
    (var-set active-passengers (+ (var-get active-passengers) u1))
    
    (ok "Passenger registered successfully")
  )
)

;; Request a ride with location and fare details
(define-public (request-ride (pickup (string-ascii 100)) (destination (string-ascii 100)) (fare uint))
  (let (
    (caller tx-sender)
    (ride-id (var-get next-ride-id))
  )
    (asserts! (> fare u0) ERR_INVALID_AMOUNT)
    (asserts! (is-some (map-get? passengers { passenger: caller })) ERR_NOT_FOUND)
    
    ;; Transfer fare to contract as escrow
    (try! (stx-transfer? fare caller (as-contract tx-sender)))
    
    ;; Create ride record
    (map-set rides
      { ride-id: ride-id }
      {
        passenger: caller,
        driver: none,
        pickup-location: pickup,
        destination: destination,
        fare-amount: fare,
        status: "requested",
        created-block: stacks-block-height,
        matched-block: none,
        completed-block: none,
        passenger-rating: none,
        driver-rating: none,
        dispute-id: none
      }
    )
    
    ;; Increment ride counter
    (var-set next-ride-id (+ ride-id u1))
    
    (ok ride-id)
  )
)

;; Driver accepts a ride request
(define-public (accept-ride (ride-id uint))
  (let (
    (caller tx-sender)
    (ride (unwrap! (map-get? rides { ride-id: ride-id }) ERR_NOT_FOUND))
    (driver-data (unwrap! (map-get? drivers { driver: caller }) ERR_NOT_FOUND))
  )
    (asserts! (get is-active driver-data) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status ride) "requested") ERR_INVALID_STATUS)
    
    ;; Update ride with driver assignment
    (map-set rides
      { ride-id: ride-id }
      (merge ride {
        driver: (some caller),
        status: "matched",
        matched-block: (some stacks-block-height)
      })
    )
    
    ;; Update driver's total rides
    (map-set drivers
      { driver: caller }
      (merge driver-data {
        total-rides: (+ (get total-rides driver-data) u1)
      })
    )
    
    (ok "Ride accepted successfully")
  )
)

;; Mark ride as in progress
(define-public (start-ride (ride-id uint))
  (let (
    (caller tx-sender)
    (ride (unwrap! (map-get? rides { ride-id: ride-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq (some caller) (get driver ride)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status ride) "matched") ERR_INVALID_STATUS)
    
    ;; Update ride status
    (map-set rides
      { ride-id: ride-id }
      (merge ride { status: "in-progress" })
    )
    
    (ok "Ride started successfully")
  )
)

;; Complete ride and process payment
(define-public (complete-ride (ride-id uint))
  (let (
    (caller tx-sender)
    (ride (unwrap! (map-get? rides { ride-id: ride-id }) ERR_NOT_FOUND))
    (driver-principal (unwrap! (get driver ride) ERR_NOT_FOUND))
    (fare (get fare-amount ride))
    (platform-fee (calculate-platform-fee fare))
    (driver-payout (calculate-driver-payout fare))
    (driver-data (unwrap! (map-get? drivers { driver: driver-principal }) ERR_NOT_FOUND))
    (passenger-data (unwrap! (map-get? passengers { passenger: (get passenger ride) }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq caller driver-principal) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status ride) "in-progress") ERR_INVALID_STATUS)
    
    ;; Transfer payment to driver
    (try! (as-contract (stx-transfer? driver-payout tx-sender driver-principal)))
    
    ;; Update platform revenue
    (var-set platform-revenue (+ (var-get platform-revenue) platform-fee))
    
    ;; Update ride status
    (map-set rides
      { ride-id: ride-id }
      (merge ride {
        status: "completed",
        completed-block: (some stacks-block-height)
      })
    )
    
    ;; Update driver statistics
    (map-set drivers
      { driver: driver-principal }
      (merge driver-data {
        completed-rides: (+ (get completed-rides driver-data) u1),
        total-earnings: (+ (get total-earnings driver-data) driver-payout)
      })
    )
    
    ;; Update passenger statistics
    (map-set passengers
      { passenger: (get passenger ride) }
      (merge passenger-data {
        total-rides: (+ (get total-rides passenger-data) u1),
        total-spent: (+ (get total-spent passenger-data) fare)
      })
    )
    
    ;; Update total rides counter
    (var-set total-rides (+ (var-get total-rides) u1))
    
    (ok driver-payout)
  )
)

;; Rate a completed ride (mutual rating system)
(define-public (rate-ride (ride-id uint) (rating uint))
  (let (
    (caller tx-sender)
    (ride (unwrap! (map-get? rides { ride-id: ride-id }) ERR_NOT_FOUND))
    (passenger-principal (get passenger ride))
    (driver-principal (unwrap! (get driver ride) ERR_NOT_FOUND))
  )
    (asserts! (>= rating MIN_RATING) ERR_INVALID_RATING)
    (asserts! (<= rating MAX_RATING) ERR_INVALID_RATING)
    (asserts! (is-eq (get status ride) "completed") ERR_INVALID_STATUS)
    
    (if (is-eq caller passenger-principal)
      ;; Passenger rating driver
      (let (
        (driver-data (unwrap! (map-get? drivers { driver: driver-principal }) ERR_NOT_FOUND))
      )
        (asserts! (is-none (get driver-rating ride)) ERR_ALREADY_EXISTS)
        
        ;; Update ride with rating
        (map-set rides
          { ride-id: ride-id }
          (merge ride { driver-rating: (some rating) })
        )
        
        ;; Update driver's rating statistics
        (map-set drivers
          { driver: driver-principal }
          (merge driver-data {
            rating-sum: (+ (get rating-sum driver-data) rating),
            rating-count: (+ (get rating-count driver-data) u1)
          })
        )
        
        (ok "Driver rated successfully")
      )
      
      ;; Driver rating passenger
      (if (is-eq caller driver-principal)
        (let (
          (passenger-data (unwrap! (map-get? passengers { passenger: passenger-principal }) ERR_NOT_FOUND))
        )
          (asserts! (is-none (get passenger-rating ride)) ERR_ALREADY_EXISTS)
          
          ;; Update ride with rating
          (map-set rides
            { ride-id: ride-id }
            (merge ride { passenger-rating: (some rating) })
          )
          
          ;; Update passenger's rating statistics
          (map-set passengers
            { passenger: passenger-principal }
            (merge passenger-data {
              rating-sum: (+ (get rating-sum passenger-data) rating),
              rating-count: (+ (get rating-count passenger-data) u1)
            })
          )
          
          (ok "Passenger rated successfully")
        )
        ERR_UNAUTHORIZED
      )
    )
  )
)

;; Create a dispute for a ride
(define-public (create-dispute (ride-id uint) (reason (string-ascii 200)))
  (let (
    (caller tx-sender)
    (ride (unwrap! (map-get? rides { ride-id: ride-id }) ERR_NOT_FOUND))
    (dispute-id (var-get next-dispute-id))
    (passenger-principal (get passenger ride))
    (driver-principal (unwrap! (get driver ride) ERR_NOT_FOUND))
  )
    (asserts! (or (is-eq caller passenger-principal) (is-eq caller driver-principal)) ERR_UNAUTHORIZED)
    (asserts! (is-none (get dispute-id ride)) ERR_DISPUTE_EXISTS)
    
    ;; Determine respondent
    (let (
      (respondent (if (is-eq caller passenger-principal) driver-principal passenger-principal))
    )
      ;; Create dispute record
      (map-set disputes
        { dispute-id: dispute-id }
        {
          ride-id: ride-id,
          complainant: caller,
          respondent: respondent,
          reason: reason,
          status: "open",
          resolution: none,
          created-block: stacks-block-height,
          resolved-block: none,
          refund-amount: u0
        }
      )
      
      ;; Link dispute to ride
      (map-set rides
        { ride-id: ride-id }
        (merge ride {
          status: "disputed",
          dispute-id: (some dispute-id)
        })
      )
      
      ;; Increment dispute counter
      (var-set next-dispute-id (+ dispute-id u1))
      
      (ok dispute-id)
    )
  )
)

;; ===== READ-ONLY FUNCTIONS =====

;; Get driver profile and ratings
(define-read-only (get-driver (driver principal))
  (match (map-get? drivers { driver: driver })
    driver-data (ok {
      driver: driver,
      stake: (get stake driver-data),
      total-rides: (get total-rides driver-data),
      completed-rides: (get completed-rides driver-data),
      total-earnings: (get total-earnings driver-data),
      average-rating: (get-average-rating (get rating-sum driver-data) (get rating-count driver-data)),
      is-active: (get is-active driver-data),
      license-verified: (get license-verified driver-data)
    })
    ERR_NOT_FOUND
  )
)

;; Get passenger profile and history
(define-read-only (get-passenger (passenger principal))
  (match (map-get? passengers { passenger: passenger })
    passenger-data (ok {
      passenger: passenger,
      total-rides: (get total-rides passenger-data),
      total-spent: (get total-spent passenger-data),
      average-rating: (get-average-rating (get rating-sum passenger-data) (get rating-count passenger-data))
    })
    ERR_NOT_FOUND
  )
)

;; Get ride details and status
(define-read-only (get-ride (ride-id uint))
  (map-get? rides { ride-id: ride-id })
)

;; Get dispute information
(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  (ok {
    total-rides: (var-get total-rides),
    active-drivers: (var-get active-drivers),
    active-passengers: (var-get active-passengers),
    platform-revenue: (var-get platform-revenue),
    next-ride-id: (var-get next-ride-id)
  })
)

;; Get all open ride requests (simplified version - would use indexing in production)
(define-read-only (get-ride-status (ride-id uint))
  (match (map-get? rides { ride-id: ride-id })
    ride-data (ok (get status ride-data))
    ERR_NOT_FOUND
  )
)

;; title: ride-coordinator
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

