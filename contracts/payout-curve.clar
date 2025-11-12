;; Payout Curve Contract
;; Implements tiered payment structure for water quality improvements
;; Calculates rewards based on mg/L reductions and attainment days

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-unauthorized (err u301))
(define-constant err-invalid-claim (err u302))
(define-constant err-insufficient-funds (err u303))
(define-constant err-already-claimed (err u304))
(define-constant err-tier-not-found (err u305))
(define-constant err-invalid-tier (err u306))

;; Scaling factor
(define-constant scaling-factor u1000)
(define-constant percentage-scale u10000) ;; 10000 = 100%

;; Data variables
(define-data-var total-payouts uint u0)
(define-data-var claim-counter uint u0)
(define-data-var tier-counter uint u0)
(define-data-var fund-balance uint u0)

;; Data maps
(define-map payout-tiers
    { tier-id: uint }
    {
        name: (string-ascii 30),
        reduction-threshold: uint,  ;; mg/L reduction required (scaled)
        payout-per-mg: uint,        ;; Payment per mg/L (in microSTX)
        bonus-multiplier: uint,     ;; Multiplier for exceeding threshold (scaled by 100)
        is-active: bool
    }
)

(define-map attainment-days
    { project-id: uint, period-start: uint }
    {
        days-achieved: uint,
        no3-avg-reduction: uint,
        po4-avg-reduction: uint,
        turbidity-avg-reduction: uint,
        samples-count: uint
    }
)

(define-map payout-claims
    { claim-id: uint }
    {
        claimant: principal,
        project-id: uint,
        tier-id: uint,
        period-start: uint,
        period-end: uint,
        no3-reduction: uint,
        po4-reduction: uint,
        total-payout: uint,
        timestamp: uint,
        is-paid: bool
    }
)

(define-map project-registry
    { project-id: uint }
    {
        owner: principal,
        location: (string-ascii 50),
        baseline-id: uint,
        is-active: bool
    }
)

(define-map authorized-validators
    { validator: principal }
    { is-authorized: bool }
)

;; Authorization
(define-public (add-validator (validator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-validators { validator: validator } { is-authorized: true }))
    )
)

(define-public (remove-validator (validator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-validators { validator: validator } { is-authorized: false }))
    )
)

(define-read-only (is-validator (validator principal))
    (default-to false (get is-authorized (map-get? authorized-validators { validator: validator })))
)

;; Tier management
(define-public (create-tier
    (name (string-ascii 30))
    (threshold uint)
    (payout-rate uint)
    (bonus uint))
    (let
        (
            (new-tier-id (+ (var-get tier-counter) u1))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (and (> threshold u0) (> payout-rate u0)) err-invalid-tier)
        
        (map-set payout-tiers
            { tier-id: new-tier-id }
            {
                name: name,
                reduction-threshold: threshold,
                payout-per-mg: payout-rate,
                bonus-multiplier: bonus,
                is-active: true
            }
        )
        (var-set tier-counter new-tier-id)
        (ok new-tier-id)
    )
)

(define-public (update-tier-status (tier-id uint) (active bool))
    (let
        (
            (tier (unwrap! (map-get? payout-tiers { tier-id: tier-id }) err-tier-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set payout-tiers
            { tier-id: tier-id }
            (merge tier { is-active: active })
        ))
    )
)

;; Project registration
(define-public (register-project
    (project-id uint)
    (location (string-ascii 50))
    (baseline-id uint))
    (begin
        (asserts! (or (is-eq tx-sender contract-owner) (is-validator tx-sender)) err-unauthorized)
        (ok (map-set project-registry
            { project-id: project-id }
            {
                owner: tx-sender,
                location: location,
                baseline-id: baseline-id,
                is-active: true
            }
        ))
    )
)

;; Record attainment days
(define-public (record-attainment
    (project-id uint)
    (period-start uint)
    (days uint)
    (no3-reduction uint)
    (po4-reduction uint)
    (turbidity-reduction uint)
    (samples uint))
    (begin
        (asserts! (or (is-eq tx-sender contract-owner) (is-validator tx-sender)) err-unauthorized)
        (asserts! (and (> days u0) (> samples u0)) err-invalid-claim)
        
        (ok (map-set attainment-days
            { project-id: project-id, period-start: period-start }
            {
                days-achieved: days,
                no3-avg-reduction: no3-reduction,
                po4-avg-reduction: po4-reduction,
                turbidity-avg-reduction: turbidity-reduction,
                samples-count: samples
            }
        ))
    )
)

;; Calculate payout
(define-private (calculate-payout
    (tier-id uint)
    (no3-reduction uint)
    (po4-reduction uint)
    (days-count uint))
    (let
        (
            (tier (unwrap-panic (map-get? payout-tiers { tier-id: tier-id })))
            (total-reduction (+ no3-reduction po4-reduction))
            (base-payout (* total-reduction (get payout-per-mg tier)))
            (threshold (get reduction-threshold tier))
        )
        (if (>= total-reduction threshold)
            (let
                (
                    (bonus-amount (/ (* base-payout (get bonus-multiplier tier)) u100))
                )
                (/ (* (+ base-payout bonus-amount) days-count) u30)
            )
            (/ (* base-payout days-count) u30)
        )
    )
)

;; Submit claim
(define-public (submit-claim
    (project-id uint)
    (tier-id uint)
    (period-start uint)
    (period-end uint))
    (let
        (
            (project (unwrap! (map-get? project-registry { project-id: project-id }) err-invalid-claim))
            (tier (unwrap! (map-get? payout-tiers { tier-id: tier-id }) err-tier-not-found))
            (attainment (unwrap! (map-get? attainment-days { project-id: project-id, period-start: period-start }) err-invalid-claim))
            (new-claim-id (+ (var-get claim-counter) u1))
            (calculated-payout (calculate-payout 
                tier-id 
                (get no3-avg-reduction attainment)
                (get po4-avg-reduction attainment)
                (get days-achieved attainment)))
        )
        (asserts! (is-eq tx-sender (get owner project)) err-unauthorized)
        (asserts! (get is-active tier) err-tier-not-found)
        (asserts! (<= calculated-payout (var-get fund-balance)) err-insufficient-funds)
        
        (map-set payout-claims
            { claim-id: new-claim-id }
            {
                claimant: tx-sender,
                project-id: project-id,
                tier-id: tier-id,
                period-start: period-start,
                period-end: period-end,
                no3-reduction: (get no3-avg-reduction attainment),
                po4-reduction: (get po4-avg-reduction attainment),
                total-payout: calculated-payout,
                timestamp: stacks-block-height,
                is-paid: false
            }
        )
        (var-set claim-counter new-claim-id)
        (ok new-claim-id)
    )
)

;; Process payout
(define-public (process-payout (claim-id uint))
    (let
        (
            (claim (unwrap! (map-get? payout-claims { claim-id: claim-id }) err-invalid-claim))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-validator tx-sender)) err-unauthorized)
        (asserts! (not (get is-paid claim)) err-already-claimed)
        (asserts! (<= (get total-payout claim) (var-get fund-balance)) err-insufficient-funds)
        
        (var-set fund-balance (- (var-get fund-balance) (get total-payout claim)))
        (var-set total-payouts (+ (var-get total-payouts) (get total-payout claim)))
        
        (ok (map-set payout-claims
            { claim-id: claim-id }
            (merge claim { is-paid: true })
        ))
    )
)

;; Fund management
(define-public (add-funds (amount uint))
    (begin
        (asserts! (> amount u0) err-invalid-claim)
        (var-set fund-balance (+ (var-get fund-balance) amount))
        (ok (var-get fund-balance))
    )
)

;; Read-only functions
(define-read-only (get-tier (tier-id uint))
    (map-get? payout-tiers { tier-id: tier-id })
)

(define-read-only (get-claim (claim-id uint))
    (map-get? payout-claims { claim-id: claim-id })
)

(define-read-only (get-project (project-id uint))
    (map-get? project-registry { project-id: project-id })
)

(define-read-only (get-attainment (project-id uint) (period-start uint))
    (map-get? attainment-days { project-id: project-id, period-start: period-start })
)

(define-read-only (get-fund-balance)
    (var-get fund-balance)
)

(define-read-only (get-total-payouts)
    (var-get total-payouts)
)

(define-read-only (get-claim-count)
    (var-get claim-counter)
)

