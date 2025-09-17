;; Waybill Tracker Contract
;; Manages the complete lifecycle of shipments in the cold storage system

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-not-found (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-carrier (err u105))
(define-constant err-dispute-exists (err u106))
(define-constant err-invalid-dispute (err u107))

;; Data Variables
(define-data-var next-waybill-id uint u1)
(define-data-var next-checkpoint-id uint u1)
(define-data-var next-dispute-id uint u1)

;; Status Constants
(define-constant status-created u0)
(define-constant status-in-transit u1)
(define-constant status-at-checkpoint u2)
(define-constant status-delivered u3)
(define-constant status-disputed u4)
(define-constant status-cancelled u5)

;; Data Structures

;; Waybill represents a shipment
(define-map waybills
    { waybill-id: uint }
    {
        shipper: principal,
        consignee: principal,
        carrier: (optional principal),
        origin: (string-ascii 100),
        destination: (string-ascii 100),
        cargo-description: (string-ascii 200),
        declared-value: uint,
        status: uint,
        created-at: uint,
        updated-at: uint,
        current-location: (optional (string-ascii 100)),
        temperature-requirements: {
            min-temp: int,  ;; in celsius * 100
            max-temp: int   ;; in celsius * 100
        },
        metadata-uri: (optional (string-utf8 256))
    }
)

;; Checkpoint verifications for shipments
(define-map checkpoint-verifications
    { checkpoint-id: uint }
    {
        waybill-id: uint,
        location: (string-ascii 100),
        verified-by: principal,
        verification-time: uint,
        notes: (optional (string-ascii 500)),
        temperature-compliant: bool,
        proof-hash: (optional (buff 32))
    }
)

;; Carrier assignments and performance tracking
(define-map carrier-assignments
    { waybill-id: uint }
    {
        current-carrier: principal,
        assigned-at: uint,
        assigned-by: principal,
        previous-carrier: (optional principal),
        transfer-reason: (optional (string-ascii 200))
    }
)

;; Dispute records
(define-map dispute-records
    { dispute-id: uint }
    {
        waybill-id: uint,
        disputed-by: principal,
        dispute-type: (string-ascii 50), ;; "DAMAGE", "DELAY", "TEMPERATURE", "MISSING"
        description: (string-ascii 500),
        status: uint, ;; 0: Open, 1: Under Review, 2: Resolved, 3: Rejected
        created-at: uint,
        resolved-at: (optional uint),
        resolved-by: (optional principal),
        resolution-notes: (optional (string-ascii 500))
    }
)

;; Carrier performance metrics
(define-map carrier-performance
    { carrier: principal }
    {
        total-shipments: uint,
        completed-shipments: uint,
        disputes-count: uint,
        avg-delivery-time: uint,
        reputation-score: uint, ;; 0-100
        last-updated: uint
    }
)

;; Authorized operators (can update shipment status)
(define-map authorized-operators
    { operator: principal }
    {
        authorized-by: principal,
        authorized-at: uint,
        is-active: bool,
        permissions: uint ;; Bitfield for permissions
    }
)

;; Private Functions

(define-private (is-authorized-operator (operator principal))
    (or 
        (is-eq operator contract-owner)
        (match (map-get? authorized-operators { operator: operator })
            op-info (get is-active op-info)
            false
        )
    )
)

(define-private (can-update-waybill (waybill-id uint) (caller principal))
    (match (map-get? waybills { waybill-id: waybill-id })
        waybill-info (or 
            (is-eq caller (get shipper waybill-info))
            (is-eq caller (get consignee waybill-info))
            (match (get carrier waybill-info)
                carrier (is-eq caller carrier)
                false
            )
            (is-authorized-operator caller)
        )
        false
    )
)

(define-private (update-carrier-performance (carrier principal) (completed bool))
    (let 
        (
            (current-perf (default-to 
                {
                    total-shipments: u0,
                    completed-shipments: u0,
                    disputes-count: u0,
                    avg-delivery-time: u0,
                    reputation-score: u100,
                    last-updated: stacks-block-height
                }
                (map-get? carrier-performance { carrier: carrier })
            ))
            (new-total (+ (get total-shipments current-perf) u1))
            (new-completed (if completed 
                (+ (get completed-shipments current-perf) u1) 
                (get completed-shipments current-perf)
            ))
        )
        (map-set carrier-performance
            { carrier: carrier }
            (merge current-perf {
                total-shipments: new-total,
                completed-shipments: new-completed,
                last-updated: stacks-block-height
            })
        )
    )
)

;; Public Functions

;; Create a new waybill
(define-public (create-waybill (consignee principal)
                              (origin (string-ascii 100))
                              (destination (string-ascii 100))
                              (cargo-description (string-ascii 200))
                              (declared-value uint)
                              (min-temp int)
                              (max-temp int)
                              (metadata-uri (optional (string-utf8 256))))
    (let 
        (
            (waybill-id (var-get next-waybill-id))
        )
        (map-set waybills
            { waybill-id: waybill-id }
            {
                shipper: tx-sender,
                consignee: consignee,
                carrier: none,
                origin: origin,
                destination: destination,
                cargo-description: cargo-description,
                declared-value: declared-value,
                status: status-created,
                created-at: stacks-block-height,
                updated-at: stacks-block-height,
                current-location: (some origin),
                temperature-requirements: {
                    min-temp: min-temp,
                    max-temp: max-temp
                },
                metadata-uri: metadata-uri
            }
        )
        (var-set next-waybill-id (+ waybill-id u1))
        (ok waybill-id)
    )
)

;; Assign carrier to waybill
(define-public (assign-carrier (waybill-id uint) (carrier principal))
    (let 
        (
            (waybill-info (unwrap! (map-get? waybills { waybill-id: waybill-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get shipper waybill-info)) err-unauthorized)
        (asserts! (is-eq (get status waybill-info) status-created) err-invalid-status)
        
        ;; Update waybill with carrier
        (map-set waybills
            { waybill-id: waybill-id }
            (merge waybill-info {
                carrier: (some carrier),
                status: status-in-transit,
                updated-at: stacks-block-height
            })
        )
        
        ;; Record carrier assignment
        (map-set carrier-assignments
            { waybill-id: waybill-id }
            {
                current-carrier: carrier,
                assigned-at: stacks-block-height,
                assigned-by: tx-sender,
                previous-carrier: none,
                transfer-reason: none
            }
        )
        
        (ok true)
    )
)

;; Update shipment status and location
(define-public (update-shipment-status (waybill-id uint) 
                                      (new-status uint) 
                                      (current-location (optional (string-ascii 100))))
    (let 
        (
            (waybill-info (unwrap! (map-get? waybills { waybill-id: waybill-id }) err-not-found))
        )
        (asserts! (can-update-waybill waybill-id tx-sender) err-unauthorized)
        (asserts! (<= new-status status-cancelled) err-invalid-status)
        
        (map-set waybills
            { waybill-id: waybill-id }
            (merge waybill-info {
                status: new-status,
                current-location: current-location,
                updated-at: stacks-block-height
            })
        )
        
        ;; Update carrier performance if delivery completed
        (if (is-eq new-status status-delivered)
            (match (get carrier waybill-info)
                carrier (update-carrier-performance carrier true)
                true
            )
            true
        )
        
        (ok true)
    )
)

;; Verify checkpoint
(define-public (verify-checkpoint (waybill-id uint)
                                 (location (string-ascii 100))
                                 (notes (optional (string-ascii 500)))
                                 (temperature-compliant bool)
                                 (proof-hash (optional (buff 32))))
    (let 
        (
            (checkpoint-id (var-get next-checkpoint-id))
            (waybill-info (unwrap! (map-get? waybills { waybill-id: waybill-id }) err-not-found))
        )
        (asserts! (can-update-waybill waybill-id tx-sender) err-unauthorized)
        
        ;; Record checkpoint verification
        (map-set checkpoint-verifications
            { checkpoint-id: checkpoint-id }
            {
                waybill-id: waybill-id,
                location: location,
                verified-by: tx-sender,
                verification-time: stacks-block-height,
                notes: notes,
                temperature-compliant: temperature-compliant,
                proof-hash: proof-hash
            }
        )
        
        ;; Update waybill location and status
        (map-set waybills
            { waybill-id: waybill-id }
            (merge waybill-info {
                current-location: (some location),
                status: status-at-checkpoint,
                updated-at: stacks-block-height
            })
        )
        
        (var-set next-checkpoint-id (+ checkpoint-id u1))
        (ok checkpoint-id)
    )
)

;; Transfer carrier responsibility
(define-public (transfer-carrier (waybill-id uint) 
                                (new-carrier principal) 
                                (transfer-reason (string-ascii 200)))
    (let 
        (
            (waybill-info (unwrap! (map-get? waybills { waybill-id: waybill-id }) err-not-found))
            (current-assignment (unwrap! (map-get? carrier-assignments { waybill-id: waybill-id }) err-not-found))
        )
        (asserts! (or 
            (is-eq tx-sender (get current-carrier current-assignment))
            (is-eq tx-sender (get shipper waybill-info))
        ) err-unauthorized)
        
        ;; Update waybill carrier
        (map-set waybills
            { waybill-id: waybill-id }
            (merge waybill-info {
                carrier: (some new-carrier),
                updated-at: stacks-block-height
            })
        )
        
        ;; Update carrier assignment
        (map-set carrier-assignments
            { waybill-id: waybill-id }
            {
                current-carrier: new-carrier,
                assigned-at: stacks-block-height,
                assigned-by: tx-sender,
                previous-carrier: (some (get current-carrier current-assignment)),
                transfer-reason: (some transfer-reason)
            }
        )
        
        (ok true)
    )
)

;; Confirm delivery
(define-public (confirm-delivery (waybill-id uint) (delivery-notes (optional (string-ascii 500))))
    (let 
        (
            (waybill-info (unwrap! (map-get? waybills { waybill-id: waybill-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get consignee waybill-info)) err-unauthorized)
        (asserts! (not (is-eq (get status waybill-info) status-delivered)) err-invalid-status)
        
        (try! (update-shipment-status waybill-id status-delivered (get current-location waybill-info)))
        
        ;; Could add delivery confirmation checkpoint here if needed
        (ok true)
    )
)

;; Create dispute
(define-public (create-dispute (waybill-id uint)
                              (dispute-type (string-ascii 50))
                              (description (string-ascii 500)))
    (let 
        (
            (dispute-id (var-get next-dispute-id))
            (waybill-info (unwrap! (map-get? waybills { waybill-id: waybill-id }) err-not-found))
        )
        (asserts! (or 
            (is-eq tx-sender (get shipper waybill-info))
            (is-eq tx-sender (get consignee waybill-info))
        ) err-unauthorized)
        
        (map-set dispute-records
            { dispute-id: dispute-id }
            {
                waybill-id: waybill-id,
                disputed-by: tx-sender,
                dispute-type: dispute-type,
                description: description,
                status: u0, ;; Open
                created-at: stacks-block-height,
                resolved-at: none,
                resolved-by: none,
                resolution-notes: none
            }
        )
        
        ;; Update waybill status to disputed
        (map-set waybills
            { waybill-id: waybill-id }
            (merge waybill-info {
                status: status-disputed,
                updated-at: stacks-block-height
            })
        )
        
        (var-set next-dispute-id (+ dispute-id u1))
        (ok dispute-id)
    )
)

;; Resolve dispute (owner only)
(define-public (resolve-dispute (dispute-id uint) 
                               (resolution-notes (string-ascii 500))
                               (restore-waybill-status uint))
    (let 
        (
            (dispute-info (unwrap! (map-get? dispute-records { dispute-id: dispute-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        ;; Update dispute record
        (map-set dispute-records
            { dispute-id: dispute-id }
            (merge dispute-info {
                status: u2, ;; Resolved
                resolved-at: (some stacks-block-height),
                resolved-by: (some tx-sender),
                resolution-notes: (some resolution-notes)
            })
        )
        
        ;; Restore waybill status
        (try! (update-shipment-status (get waybill-id dispute-info) restore-waybill-status none))
        
        (ok true)
    )
)

;; Authorize operator
(define-public (authorize-operator (operator principal) (permissions uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-operators
            { operator: operator }
            {
                authorized-by: tx-sender,
                authorized-at: stacks-block-height,
                is-active: true,
                permissions: permissions
            }
        )
        (ok true)
    )
)

;; Read-only Functions

;; Get waybill information
(define-read-only (get-waybill (waybill-id uint))
    (map-get? waybills { waybill-id: waybill-id })
)

;; Get checkpoint verification
(define-read-only (get-checkpoint (checkpoint-id uint))
    (map-get? checkpoint-verifications { checkpoint-id: checkpoint-id })
)

;; Get carrier assignment
(define-read-only (get-carrier-assignment (waybill-id uint))
    (map-get? carrier-assignments { waybill-id: waybill-id })
)

;; Get dispute information
(define-read-only (get-dispute (dispute-id uint))
    (map-get? dispute-records { dispute-id: dispute-id })
)

;; Get carrier performance
(define-read-only (get-carrier-performance (carrier principal))
    (map-get? carrier-performance { carrier: carrier })
)

;; Check if operator is authorized
(define-read-only (is-operator-authorized (operator principal))
    (is-authorized-operator operator)
)

;; Get next IDs
(define-read-only (get-next-waybill-id)
    (var-get next-waybill-id)
)

(define-read-only (get-next-checkpoint-id)
    (var-get next-checkpoint-id)
)

(define-read-only (get-next-dispute-id)
    (var-get next-dispute-id)
)
