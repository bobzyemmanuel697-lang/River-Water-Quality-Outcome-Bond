;; Flow Normalizer Contract
;; Normalizes water quality loads by discharge and seasonal factors
;; Ensures accurate comparisons across varying flow conditions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-unauthorized (err u201))
(define-constant err-invalid-data (err u202))
(define-constant err-baseline-not-found (err u203))
(define-constant err-invalid-season (err u204))
(define-constant err-division-by-zero (err u205))

;; Scaling factor for precision (1000 = 3 decimal places)
(define-constant scaling-factor u1000)

;; Data variables
(define-data-var baseline-counter uint u0)
(define-data-var normalization-counter uint u0)

;; Seasonal adjustment factors (scaled by 1000)
;; Spring = March-May, Summer = June-Aug, Fall = Sept-Nov, Winter = Dec-Feb
(define-data-var spring-factor uint u1000)
(define-data-var summer-factor uint u1200)
(define-data-var fall-factor uint u900)
(define-data-var winter-factor uint u800)

;; Data maps
(define-map baseline-data
    { baseline-id: uint }
    {
        location: (string-ascii 50),
        average-flow: uint,
        average-no3: uint,
        average-po4: uint,
        average-turbidity: uint,
        sample-count: uint,
        start-block: uint,
        end-block: uint
    }
)

(define-map normalized-loads
    { normalization-id: uint }
    {
        raw-reading-id: uint,
        baseline-id: uint,
        normalized-no3: uint,
        normalized-po4: uint,
        normalized-turbidity: uint,
        flow-adjustment: uint,
        seasonal-adjustment: uint,
        timestamp: uint
    }
)

(define-map authorized-normalizers
    { normalizer: principal }
    { is-authorized: bool }
)

;; Authorization functions
(define-public (add-normalizer (normalizer principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-normalizers { normalizer: normalizer } { is-authorized: true }))
    )
)

(define-public (remove-normalizer (normalizer principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-normalizers { normalizer: normalizer } { is-authorized: false }))
    )
)

(define-read-only (is-authorized-normalizer (normalizer principal))
    (default-to false (get is-authorized (map-get? authorized-normalizers { normalizer: normalizer })))
)

;; Baseline management
(define-public (create-baseline
    (location (string-ascii 50))
    (avg-flow uint)
    (avg-no3 uint)
    (avg-po4 uint)
    (avg-turbidity uint)
    (sample-count uint))
    (let
        (
            (new-baseline-id (+ (var-get baseline-counter) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-authorized-normalizer tx-sender)) err-unauthorized)
        (asserts! (and (> avg-flow u0) (> sample-count u0)) err-invalid-data)
        
        (map-set baseline-data
            { baseline-id: new-baseline-id }
            {
                location: location,
                average-flow: avg-flow,
                average-no3: avg-no3,
                average-po4: avg-po4,
                average-turbidity: avg-turbidity,
                sample-count: sample-count,
                start-block: stacks-block-height,
                end-block: (+ stacks-block-height u52560) ;; ~1 year in blocks (10 min blocks)
            }
        )
        (var-set baseline-counter new-baseline-id)
        (ok new-baseline-id)
    )
)

;; Seasonal adjustment updates
(define-public (update-seasonal-factors
    (spring uint)
    (summer uint)
    (fall uint)
    (winter uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (and (> spring u0) (> summer u0) (> fall u0) (> winter u0)) err-invalid-data)
        
        (var-set spring-factor spring)
        (var-set summer-factor summer)
        (var-set fall-factor fall)
        (var-set winter-factor winter)
        (ok true)
    )
)

;; Get seasonal factor based on block height (approximation)
(define-private (get-seasonal-factor (block uint))
    (let
        (
            (blocks-per-year u52560)
            (block-in-year (mod block blocks-per-year))
            (season-quarter (/ (* block-in-year u4) blocks-per-year))
        )
        (if (is-eq season-quarter u0)
            (var-get winter-factor)
            (if (is-eq season-quarter u1)
                (var-get spring-factor)
                (if (is-eq season-quarter u2)
                    (var-get summer-factor)
                    (var-get fall-factor)
                )
            )
        )
    )
)

;; Normalization function
(define-public (normalize-reading
    (reading-id uint)
    (baseline-id uint)
    (current-flow uint)
    (current-no3 uint)
    (current-po4 uint)
    (current-turbidity uint))
    (let
        (
            (baseline (unwrap! (map-get? baseline-data { baseline-id: baseline-id }) err-baseline-not-found))
            (new-norm-id (+ (var-get normalization-counter) u1))
            (seasonal-factor (get-seasonal-factor stacks-block-height))
            (flow-ratio (calculate-flow-ratio current-flow (get average-flow baseline)))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-authorized-normalizer tx-sender)) err-unauthorized)
        (asserts! (and (> current-flow u0) (> (get average-flow baseline) u0)) err-division-by-zero)
        
        (let
            (
                (norm-no3 (normalize-value current-no3 flow-ratio seasonal-factor))
                (norm-po4 (normalize-value current-po4 flow-ratio seasonal-factor))
                (norm-turbidity (normalize-value current-turbidity flow-ratio seasonal-factor))
            )
            (map-set normalized-loads
                { normalization-id: new-norm-id }
                {
                    raw-reading-id: reading-id,
                    baseline-id: baseline-id,
                    normalized-no3: norm-no3,
                    normalized-po4: norm-po4,
                    normalized-turbidity: norm-turbidity,
                    flow-adjustment: flow-ratio,
                    seasonal-adjustment: seasonal-factor,
                    timestamp: stacks-block-height
                }
            )
            (var-set normalization-counter new-norm-id)
            (ok new-norm-id)
        )
    )
)

;; Calculate flow ratio (scaled)
(define-private (calculate-flow-ratio (current-flow uint) (baseline-flow uint))
    (/ (* current-flow scaling-factor) baseline-flow)
)

;; Normalize a value with flow and seasonal adjustments
(define-private (normalize-value (value uint) (flow-ratio uint) (seasonal-factor uint))
    (let
        (
            (flow-adjusted (/ (* value flow-ratio) scaling-factor))
            (final-normalized (/ (* flow-adjusted seasonal-factor) scaling-factor))
        )
        final-normalized
    )
)

;; Read-only functions
(define-read-only (get-baseline (baseline-id uint))
    (map-get? baseline-data { baseline-id: baseline-id })
)

(define-read-only (get-normalized-load (normalization-id uint))
    (map-get? normalized-loads { normalization-id: normalization-id })
)

(define-read-only (get-seasonal-factors)
    (ok {
        spring: (var-get spring-factor),
        summer: (var-get summer-factor),
        fall: (var-get fall-factor),
        winter: (var-get winter-factor)
    })
)

(define-read-only (get-baseline-count)
    (var-get baseline-counter)
)

(define-read-only (get-normalization-count)
    (var-get normalization-counter)
)

(define-read-only (calculate-reduction-percentage (baseline-value uint) (normalized-value uint))
    (if (is-eq baseline-value u0)
        (ok u0)
        (if (>= normalized-value baseline-value)
            (ok u0)
            (ok (/ (* (- baseline-value normalized-value) u10000) baseline-value))
        )
    )
)

