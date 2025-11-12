;; Water Quality Oracle Contract
;; Manages sensor data collection and validation for river water quality metrics
;; Tracks NO3, PO4, turbidity, and flow rates with calibration attestations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-reading (err u102))
(define-constant err-sensor-not-found (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-calibration (err u105))

;; Data variables
(define-data-var reading-counter uint u0)
(define-data-var sensor-counter uint u0)

;; Data maps
(define-map sensors
    { sensor-id: uint }
    {
        owner: principal,
        sensor-type: (string-ascii 20),
        location: (string-ascii 50),
        calibration-date: uint,
        is-active: bool
    }
)

(define-map sensor-readings
    { reading-id: uint }
    {
        sensor-id: uint,
        timestamp: uint,
        no3-level: uint,      ;; Nitrate in mg/L (scaled by 1000)
        po4-level: uint,      ;; Phosphate in mg/L (scaled by 1000)
        turbidity: uint,      ;; NTU (scaled by 100)
        flow-rate: uint,      ;; m3/s (scaled by 1000)
        is-validated: bool
    }
)

(define-map calibration-records
    { sensor-id: uint, calibration-id: uint }
    {
        calibrator: principal,
        timestamp: uint,
        attestation-hash: (buff 32),
        expiry-date: uint
    }
)

(define-map authorized-operators
    { operator: principal }
    { is-authorized: bool }
)

;; Authorization functions
(define-public (add-operator (operator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-operators { operator: operator } { is-authorized: true }))
    )
)

(define-public (remove-operator (operator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-operators { operator: operator } { is-authorized: false }))
    )
)

(define-read-only (is-authorized (operator principal))
    (default-to false (get is-authorized (map-get? authorized-operators { operator: operator })))
)

;; Sensor management functions
(define-public (register-sensor (sensor-type (string-ascii 20)) (location (string-ascii 50)))
    (let
        (
            (new-sensor-id (+ (var-get sensor-counter) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-authorized tx-sender)) err-unauthorized)
        (asserts! (is-none (map-get? sensors { sensor-id: new-sensor-id })) err-already-exists)
        
        (map-set sensors
            { sensor-id: new-sensor-id }
            {
                owner: tx-sender,
                sensor-type: sensor-type,
                location: location,
                calibration-date: stacks-block-height,
                is-active: true
            }
        )
        (var-set sensor-counter new-sensor-id)
        (ok new-sensor-id)
    )
)

(define-public (update-sensor-status (sensor-id uint) (active bool))
    (let
        (
            (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
        )
        (asserts! (is-eq tx-sender (get owner sensor)) err-unauthorized)
        (ok (map-set sensors
            { sensor-id: sensor-id }
            (merge sensor { is-active: active })
        ))
    )
)

;; Calibration functions
(define-public (submit-calibration 
    (sensor-id uint)
    (attestation-hash (buff 32))
    (validity-blocks uint))
    (let
        (
            (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
            (calibration-id stacks-block-height)
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-authorized tx-sender)) err-unauthorized)
        (asserts! (> validity-blocks u0) err-invalid-calibration)
        
        (map-set calibration-records
            { sensor-id: sensor-id, calibration-id: calibration-id }
            {
                calibrator: tx-sender,
                timestamp: stacks-block-height,
                attestation-hash: attestation-hash,
                expiry-date: (+ stacks-block-height validity-blocks)
            }
        )
        
        (ok (map-set sensors
            { sensor-id: sensor-id }
            (merge sensor { calibration-date: stacks-block-height })
        ))
    )
)

;; Reading submission functions
(define-public (submit-reading
    (sensor-id uint)
    (no3 uint)
    (po4 uint)
    (turbidity uint)
    (flow uint))
    (let
        (
            (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
            (new-reading-id (+ (var-get reading-counter) u1))
        )
        (asserts! (is-eq tx-sender (get owner sensor)) err-unauthorized)
        (asserts! (get is-active sensor) err-invalid-reading)
        (asserts! (and (> no3 u0) (> po4 u0) (> turbidity u0) (> flow u0)) err-invalid-reading)
        
        (map-set sensor-readings
            { reading-id: new-reading-id }
            {
                sensor-id: sensor-id,
                timestamp: stacks-block-height,
                no3-level: no3,
                po4-level: po4,
                turbidity: turbidity,
                flow-rate: flow,
                is-validated: false
            }
        )
        (var-set reading-counter new-reading-id)
        (ok new-reading-id)
    )
)

(define-public (validate-reading (reading-id uint))
    (let
        (
            (reading (unwrap! (map-get? sensor-readings { reading-id: reading-id }) err-invalid-reading))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-authorized tx-sender)) err-unauthorized)
        
        (ok (map-set sensor-readings
            { reading-id: reading-id }
            (merge reading { is-validated: true })
        ))
    )
)

;; Read-only functions
(define-read-only (get-sensor (sensor-id uint))
    (map-get? sensors { sensor-id: sensor-id })
)

(define-read-only (get-reading (reading-id uint))
    (map-get? sensor-readings { reading-id: reading-id })
)

(define-read-only (get-calibration (sensor-id uint) (calibration-id uint))
    (map-get? calibration-records { sensor-id: sensor-id, calibration-id: calibration-id })
)

(define-read-only (get-reading-count)
    (var-get reading-counter)
)

(define-read-only (get-sensor-count)
    (var-get sensor-counter)
)

(define-read-only (is-sensor-calibrated (sensor-id uint))
    (match (map-get? sensors { sensor-id: sensor-id })
        sensor (> (get calibration-date sensor) u0)
        false
    )
)

