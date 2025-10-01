;; Decentralized Ride Sharing - Utilities Contract
;; Helper functions for location calculations, pricing algorithms, and validation utilities
;; Used by the main ride-coordinator contract for enhanced functionality

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_INVALID_INPUT (err u200))
(define-constant ERR_DIVISION_BY_ZERO (err u201))
(define-constant ERR_OVERFLOW (err u202))
(define-constant ERR_INVALID_COORDINATES (err u203))
(define-constant ERR_INVALID_TIME (err u204))

;; Constants for calculations
(define-constant PRECISION_FACTOR u1000000) ;; For decimal calculations
(define-constant INT_PRECISION_FACTOR (to-int PRECISION_FACTOR))
(define-constant EARTH_RADIUS u6371000) ;; Earth radius in meters
(define-constant BASE_FARE u1000000) ;; Base fare: 1 STX
(define-constant DISTANCE_RATE u500000) ;; Rate per km: 0.5 STX
(define-constant TIME_RATE u200000) ;; Rate per minute: 0.2 STX
(define-constant SURGE_THRESHOLD u150) ;; 1.5x surge multiplier threshold
(define-constant MAX_SURGE_MULTIPLIER u300) ;; Maximum 3x surge

;; ===== DATA STRUCTURES =====

;; Location coordinates (stored as integers for precision)
(define-map locations
  { location-id: uint }
  {
    latitude: int,  ;; Multiplied by PRECISION_FACTOR for precision
    longitude: int, ;; Multiplied by PRECISION_FACTOR for precision
    name: (string-ascii 50),
    is-active: bool
  }
)

;; Surge pricing zones
(define-map surge-zones
  { zone-id: uint }
  {
    center-lat: int,
    center-lon: int,
    radius: uint, ;; Radius in meters
    current-multiplier: uint, ;; Current surge multiplier (100 = 1.0x)
    demand-count: uint,
    supply-count: uint,
    last-updated: uint
  }
)

;; Time-based pricing modifiers
(define-map time-modifiers
  { hour-of-day: uint }
  {
    multiplier: uint, ;; 100 = 1.0x, 150 = 1.5x
    is-peak-hour: bool
  }
)

;; ===== DATA VARIABLES =====
(define-data-var next-location-id uint u1)
(define-data-var next-zone-id uint u1)
(define-data-var global-demand uint u0)
(define-data-var global-supply uint u0)

;; ===== PRIVATE FUNCTIONS =====

;; Calculate absolute value
(define-private (abs (n int))
  (if (< n 0) (- 0 n) n)
)

;; Get minimum of two values
(define-private (min (a uint) (b uint))
  (if (< a b) a b)
)

;; Get maximum of two values
(define-private (max (a uint) (b uint))
  (if (> a b) a b)
)

;; Safe division to prevent overflow
(define-private (safe-divide (numerator uint) (denominator uint))
  (if (is-eq denominator u0)
    (err ERR_DIVISION_BY_ZERO)
    (ok (/ numerator denominator))
  )
)

;; Convert degrees to radians (approximated for integer math)
(define-private (deg-to-rad-approx (degrees int))
  (/ (* degrees 31416) (* 180 10000)) ;; pi approx 3.1416
)

;; Haversine distance calculation (simplified for blockchain)
(define-private (calculate-haversine-distance (lat1 int) (lon1 int) (lat2 int) (lon2 int))
  (let (
    (dlat (abs (- lat2 lat1)))
    (dlon (abs (- lon2 lon1)))
    ;; Convert to uint for calculations
    (dlat-uint (if (>= dlat 0) (to-uint dlat) u0))
    (dlon-uint (if (>= dlon 0) (to-uint dlon) u0))
    ;; Simplified distance calculation for demo purposes
    ;; In production, would use more precise trigonometric functions
    (distance-squared (+ (* dlat-uint dlat-uint) (* dlon-uint dlon-uint)))
  )
    ;; Approximate distance in meters (simplified)
    (/ (* distance-squared u111000) PRECISION_FACTOR)
  )
)

;; Calculate surge multiplier based on supply and demand
(define-private (calculate-surge-multiplier (demand uint) (supply uint))
  (if (is-eq supply u0)
    MAX_SURGE_MULTIPLIER
    (let (
      (ratio (/ (* demand u100) supply))
    )
      (if (> ratio u200) ;; If demand is 2x supply
        (min (+ u100 (/ ratio u2)) MAX_SURGE_MULTIPLIER)
        u100 ;; Normal pricing
      )
    )
  )
)

;; ===== PUBLIC FUNCTIONS =====

;; Register a new location point
(define-public (register-location (lat int) (lon int) (name (string-ascii 50)))
  (let (
    (location-id (var-get next-location-id))
  )
    (asserts! (and (>= lat (- 0 (* 90 INT_PRECISION_FACTOR))) (<= lat (* 90 INT_PRECISION_FACTOR))) ERR_INVALID_COORDINATES)
    (asserts! (and (>= lon (- 0 (* 180 INT_PRECISION_FACTOR))) (<= lon (* 180 INT_PRECISION_FACTOR))) ERR_INVALID_COORDINATES)
    
    (map-set locations
      { location-id: location-id }
      {
        latitude: lat,
        longitude: lon,
        name: name,
        is-active: true
      }
    )
    
    (var-set next-location-id (+ location-id u1))
    (ok location-id)
  )
)

;; Calculate distance between two points
(define-public (calculate-distance (lat1 int) (lon1 int) (lat2 int) (lon2 int))
  (let (
    (distance (calculate-haversine-distance lat1 lon1 lat2 lon2))
  )
    (ok distance)
  )
)

;; Calculate base fare for a ride
(define-public (calculate-base-fare (distance uint) (estimated-time uint))
  (let (
    (distance-cost (* distance (/ DISTANCE_RATE u1000))) ;; Convert to per-meter rate
    (time-cost (* estimated-time TIME_RATE))
    (total-fare (+ BASE_FARE (+ distance-cost time-cost)))
  )
    (ok total-fare)
  )
)

;; Calculate dynamic fare with surge pricing
(define-public (calculate-dynamic-fare (distance uint) (estimated-time uint) (zone-id uint))
  (let (
    (base-fare-result (unwrap! (calculate-base-fare distance estimated-time) ERR_INVALID_INPUT))
    (zone-data (map-get? surge-zones { zone-id: zone-id }))
  )
    (match zone-data
      zone
      (let (
        (surge-multiplier (get current-multiplier zone))
        (final-fare (/ (* base-fare-result surge-multiplier) u100))
      )
        (ok final-fare)
      )
      ;; No surge zone data, return base fare
      (ok base-fare-result)
    )
  )
)

;; Update surge pricing for a zone
(define-public (update-surge-zone (zone-id uint) (demand uint) (supply uint))
  (let (
    (current-zone (map-get? surge-zones { zone-id: zone-id }))
    (new-multiplier (calculate-surge-multiplier demand supply))
  )
    (match current-zone
      zone
      (begin
        (map-set surge-zones
          { zone-id: zone-id }
          (merge zone {
            current-multiplier: new-multiplier,
            demand-count: demand,
            supply-count: supply,
            last-updated: stacks-block-height
          })
        )
        (ok new-multiplier)
      )
      ERR_INVALID_INPUT
    )
  )
)

;; Create a new surge zone
(define-public (create-surge-zone (center-lat int) (center-lon int) (radius uint))
  (let (
    (zone-id (var-get next-zone-id))
  )
    (map-set surge-zones
      { zone-id: zone-id }
      {
        center-lat: center-lat,
        center-lon: center-lon,
        radius: radius,
        current-multiplier: u100, ;; Start with 1.0x
        demand-count: u0,
        supply-count: u0,
        last-updated: stacks-block-height
      }
    )
    
    (var-set next-zone-id (+ zone-id u1))
    (ok zone-id)
  )
)

;; Set time-based pricing modifier
(define-public (set-time-modifier (hour uint) (multiplier uint) (is-peak bool))
  (begin
    (asserts! (<= hour u23) ERR_INVALID_TIME)
    (asserts! (and (>= multiplier u50) (<= multiplier u300)) ERR_INVALID_INPUT) ;; 0.5x to 3.0x
    
    (map-set time-modifiers
      { hour-of-day: hour }
      {
        multiplier: multiplier,
        is-peak-hour: is-peak
      }
    )
    
    (ok "Time modifier set successfully")
  )
)

;; Validate ride parameters
(define-public (validate-ride-request (pickup-lat int) (pickup-lon int) (dest-lat int) (dest-lon int) (max-fare uint))
  (let (
    (distance-result (unwrap! (calculate-distance pickup-lat pickup-lon dest-lat dest-lon) ERR_INVALID_INPUT))
    (estimated-time (/ distance-result u10)) ;; Rough estimate: distance in meters / 10 = time in seconds
    (base-fare-result (unwrap! (calculate-base-fare distance-result estimated-time) ERR_INVALID_INPUT))
  )
    (asserts! (> distance-result u0) ERR_INVALID_INPUT)
    (asserts! (<= distance-result u100000000) ERR_INVALID_INPUT) ;; Max 100km rides
    (asserts! (>= max-fare base-fare-result) ERR_INVALID_INPUT) ;; Max fare should cover at least base fare
    
    (ok {
      estimated-distance: distance-result,
      estimated-time: estimated-time,
      estimated-fare: base-fare-result,
      is-valid: true
    })
  )
)

;; Calculate optimal route suggestions (simplified)
(define-public (suggest-optimal-route (pickup-lat int) (pickup-lon int) (dest-lat int) (dest-lon int))
  (let (
    (direct-distance (unwrap! (calculate-distance pickup-lat pickup-lon dest-lat dest-lon) ERR_INVALID_INPUT))
    (estimated-time (/ direct-distance u15)) ;; Assume 15 m/s average speed
  )
    (ok {
      route-type: "direct",
      total-distance: direct-distance,
      estimated-duration: estimated-time,
      waypoints: u0 ;; Direct route has no waypoints
    })
  )
)

;; ===== READ-ONLY FUNCTIONS =====

;; Get location by ID
(define-read-only (get-location (location-id uint))
  (map-get? locations { location-id: location-id })
)

;; Get surge zone information
(define-read-only (get-surge-zone (zone-id uint))
  (map-get? surge-zones { zone-id: zone-id })
)

;; Get current time modifier
(define-read-only (get-time-modifier (hour uint))
  (match (map-get? time-modifiers { hour-of-day: hour })
    modifier (ok modifier)
    (ok { multiplier: u100, is-peak-hour: false }) ;; Default to 1.0x if not set
  )
)

;; Check if coordinates are within a surge zone
(define-read-only (is-in-surge-zone (lat int) (lon int) (zone-id uint))
  (match (map-get? surge-zones { zone-id: zone-id })
    zone
    (let (
      (distance-to-center (calculate-haversine-distance 
                           lat lon 
                           (get center-lat zone) 
                           (get center-lon zone)))
    )
      (ok (<= distance-to-center (get radius zone)))
    )
    (ok false)
  )
)

;; Get current global market statistics
(define-read-only (get-market-stats)
  (ok {
    global-demand: (var-get global-demand),
    global-supply: (var-get global-supply),
    total-locations: (var-get next-location-id),
    total-zones: (var-get next-zone-id)
  })
)

;; Estimate wait time based on supply/demand
(define-read-only (estimate-wait-time (zone-id uint))
  (match (map-get? surge-zones { zone-id: zone-id })
    zone
    (let (
      (demand (get demand-count zone))
      (supply (get supply-count zone))
      ;; Simple wait time calculation: more demand = longer wait
      (base-wait u300) ;; 5 minutes in seconds
      (wait-multiplier (if (> demand supply) 
                       (/ demand (max supply u1))
                       u1))
      (estimated-wait (* base-wait wait-multiplier))
    )
      (ok (min estimated-wait u1800)) ;; Cap at 30 minutes
    )
    (ok u300) ;; Default 5 minutes if zone not found
  )
)

;; title: ride-utilities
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

