;; Cold Storage Token (NFT) Contract
;; Manages NFT certificates for temperature-compliant shipments

;; SIP009 NFT-compatible functions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-token-owner (err u101))
(define-constant err-not-found (err u102))
(define-constant err-invalid-waybill (err u103))
(define-constant err-already-minted (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-insufficient-compliance (err u106))
(define-constant err-invalid-compliance-score (err u107))

;; NFT Definition
(define-non-fungible-token cold-storage-certificate uint)

;; Data Variables
(define-data-var last-token-id uint u0)
(define-data-var token-uri (optional (string-utf8 256)) none)
(define-data-var minimum-compliance-score uint u80) ;; 80% minimum for certificate eligibility

;; Data Maps
(define-map token-metadata
    { token-id: uint }
    {
        waybill-id: uint,
        shipment-origin: (string-ascii 100),
        shipment-destination: (string-ascii 100),
        temperature-compliance-score: uint, ;; 0-100 percentage
        total-temperature-readings: uint,
        critical-incidents: uint,
        certificate-type: (string-ascii 50), ;; "PREMIUM", "STANDARD", "BASIC"
        issue-date: uint,
        expiry-date: uint,
        issued-to: principal,
        verified-by: principal,
        metadata-uri: (optional (string-utf8 256))
    }
)

(define-map waybill-certificates
    { waybill-id: uint }
    { 
        token-id: uint,
        issued: bool,
        issue-date: uint
    }
)

(define-map authorized-verifiers
    { verifier: principal }
    {
        authorized-by: principal,
        authorized-at: uint,
        is-active: bool,
        verification-count: uint
    }
)

(define-map compliance-requirements
    { certificate-type: (string-ascii 50) }
    {
        min-compliance-score: uint,
        max-critical-incidents: uint,
        min-readings-required: uint,
        validity-period-blocks: uint
    }
)

;; Private Functions
(define-private (is-authorized-verifier (verifier principal))
    (or 
        (is-eq verifier contract-owner)
        (match (map-get? authorized-verifiers { verifier: verifier })
            verifier-info (get is-active verifier-info)
            false
        )
    )
)

(define-private (calculate-certificate-type (compliance-score uint) (critical-incidents uint))
    (if (and (>= compliance-score u95) (is-eq critical-incidents u0))
        "PREMIUM"
        (if (and (>= compliance-score u85) (<= critical-incidents u2))
            "STANDARD"
            "BASIC"
        )
    )
)

(define-private (get-certificate-validity-period (cert-type (string-ascii 50)))
    (match (map-get? compliance-requirements { certificate-type: cert-type })
        req (get validity-period-blocks req)
        u17280 ;; Default: ~120 days (assuming 10min blocks)
    )
)

(define-private (is-compliance-sufficient (compliance-score uint) (critical-incidents uint) (total-readings uint))
    (and 
        (>= compliance-score (var-get minimum-compliance-score))
        (<= critical-incidents u5) ;; Maximum 5 critical incidents allowed
        (>= total-readings u10) ;; Minimum 10 readings required
    )
)

;; Initialize compliance requirements
(map-set compliance-requirements
    { certificate-type: "PREMIUM" }
    {
        min-compliance-score: u95,
        max-critical-incidents: u0,
        min-readings-required: u20,
        validity-period-blocks: u25920 ;; ~180 days
    }
)

(map-set compliance-requirements
    { certificate-type: "STANDARD" }
    {
        min-compliance-score: u85,
        max-critical-incidents: u2,
        min-readings-required: u15,
        validity-period-blocks: u17280 ;; ~120 days
    }
)

(map-set compliance-requirements
    { certificate-type: "BASIC" }
    {
        min-compliance-score: u75,
        max-critical-incidents: u5,
        min-readings-required: u10,
        validity-period-blocks: u8640 ;; ~60 days
    }
)

;; Public Functions

;; SIP009 Implementation
(define-public (transfer (token-id uint) (sender principal) (recipient principal))
    (begin
        (asserts! (is-eq tx-sender sender) err-not-token-owner)
        (asserts! (is-some (nft-get-owner? cold-storage-certificate token-id)) err-not-found)
        (nft-transfer? cold-storage-certificate token-id sender recipient)
    )
)

(define-read-only (get-owner (token-id uint))
    (ok (nft-get-owner? cold-storage-certificate token-id))
)

(define-read-only (get-last-token-id)
    (ok (var-get last-token-id))
)

(define-read-only (get-token-uri (token-id uint))
    (ok (var-get token-uri))
)

;; Authorization Functions
(define-public (authorize-verifier (verifier principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-verifiers
            { verifier: verifier }
            {
                authorized-by: tx-sender,
                authorized-at: stacks-block-height,
                is-active: true,
                verification-count: u0
            }
        )
        (ok true)
    )
)

(define-public (revoke-verifier (verifier principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (match (map-get? authorized-verifiers { verifier: verifier })
            verifier-info (begin
                (map-set authorized-verifiers
                    { verifier: verifier }
                    (merge verifier-info { is-active: false })
                )
                (ok true)
            )
            err-not-found
        )
    )
)

;; Certificate Minting
(define-public (mint-certificate (waybill-id uint)
                                (shipment-origin (string-ascii 100))
                                (shipment-destination (string-ascii 100))
                                (temperature-compliance-score uint)
                                (total-temperature-readings uint)
                                (critical-incidents uint)
                                (issued-to principal)
                                (metadata-uri (optional (string-utf8 256))))
    (let 
        (
            (token-id (+ (var-get last-token-id) u1))
            (certificate-type (calculate-certificate-type temperature-compliance-score critical-incidents))
            (validity-period (get-certificate-validity-period certificate-type))
        )
        ;; Verify caller is authorized
        (asserts! (is-authorized-verifier tx-sender) err-unauthorized)
        
        ;; Check if certificate already exists for this waybill
        (asserts! (is-none (map-get? waybill-certificates { waybill-id: waybill-id })) err-already-minted)
        
        ;; Validate compliance requirements
        (asserts! (<= temperature-compliance-score u100) err-invalid-compliance-score)
        (asserts! (is-compliance-sufficient temperature-compliance-score critical-incidents total-temperature-readings) err-insufficient-compliance)
        
        ;; Mint the NFT
        (try! (nft-mint? cold-storage-certificate token-id issued-to))
        
        ;; Store metadata
        (map-set token-metadata
            { token-id: token-id }
            {
                waybill-id: waybill-id,
                shipment-origin: shipment-origin,
                shipment-destination: shipment-destination,
                temperature-compliance-score: temperature-compliance-score,
                total-temperature-readings: total-temperature-readings,
                critical-incidents: critical-incidents,
                certificate-type: certificate-type,
                issue-date: stacks-block-height,
                expiry-date: (+ stacks-block-height validity-period),
                issued-to: issued-to,
                verified-by: tx-sender,
                metadata-uri: metadata-uri
            }
        )
        
        ;; Record waybill certificate mapping
        (map-set waybill-certificates
            { waybill-id: waybill-id }
            {
                token-id: token-id,
                issued: true,
                issue-date: stacks-block-height
            }
        )
        
        ;; Update verifier count
        (match (map-get? authorized-verifiers { verifier: tx-sender })
            verifier-info (map-set authorized-verifiers
                { verifier: tx-sender }
                (merge verifier-info { verification-count: (+ (get verification-count verifier-info) u1) })
            )
            false
        )
        
        (var-set last-token-id token-id)
        (ok token-id)
    )
)

;; Burn certificate (for expired or revoked certificates)
(define-public (burn-certificate (token-id uint))
    (let 
        (
            (token-owner (unwrap! (nft-get-owner? cold-storage-certificate token-id) err-not-found))
        )
        (asserts! (or (is-eq tx-sender token-owner) (is-eq tx-sender contract-owner)) err-not-token-owner)
        (try! (nft-burn? cold-storage-certificate token-id token-owner))
        (ok true)
    )
)

;; Update minimum compliance score (owner only)
(define-public (update-minimum-compliance-score (new-score uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-score u100) err-invalid-compliance-score)
        (var-set minimum-compliance-score new-score)
        (ok true)
    )
)

;; Update token URI (owner only)
(define-public (set-token-uri (new-uri (optional (string-utf8 256))))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set token-uri new-uri)
        (ok true)
    )
)

;; Read-only Functions

;; Get certificate metadata
(define-read-only (get-certificate-metadata (token-id uint))
    (map-get? token-metadata { token-id: token-id })
)

;; Get certificate by waybill ID
(define-read-only (get-certificate-by-waybill (waybill-id uint))
    (match (map-get? waybill-certificates { waybill-id: waybill-id })
        cert-info (map-get? token-metadata { token-id: (get token-id cert-info) })
        none
    )
)

;; Check if certificate is valid (not expired)
(define-read-only (is-certificate-valid (token-id uint))
    (match (map-get? token-metadata { token-id: token-id })
        metadata (< stacks-block-height (get expiry-date metadata))
        false
    )
)

;; Get verifier information
(define-read-only (get-verifier-info (verifier principal))
    (map-get? authorized-verifiers { verifier: verifier })
)

;; Check if verifier is authorized
(define-read-only (is-verifier-authorized (verifier principal))
    (is-authorized-verifier verifier)
)

;; Get compliance requirements for certificate type
(define-read-only (get-compliance-requirements (cert-type (string-ascii 50)))
    (map-get? compliance-requirements { certificate-type: cert-type })
)

;; Get minimum compliance score
(define-read-only (get-minimum-compliance-score)
    (var-get minimum-compliance-score)
)

;; Get certificate statistics
(define-read-only (get-certificate-stats)
    {
        total-certificates: (var-get last-token-id),
        minimum-compliance-score: (var-get minimum-compliance-score)
    }
)

;; Batch certificate validation
(define-read-only (are-certificates-valid (token-ids (list 10 uint)))
    (map is-certificate-valid token-ids)
)
