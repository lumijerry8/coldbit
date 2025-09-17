;; Temperature Logger Contract
;; Records and manages temperature readings for cold storage shipments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-temperature (err u102))
(define-constant err-device-not-found (err u103))
(define-constant err-reading-not-found (err u104))
(define-constant err-invalid-range (err u105))

;; Data Variables
(define-data-var next-reading-id uint u1)
(define-data-var next-device-id uint u1)

;; Data Maps
(define-map temperature-readings
    { reading-id: uint }
    {
        device-id: uint,
        waybill-id: (optional uint),
        temperature: int, ;; Temperature in celsius * 100 (e.g., 2500 = 25.00C)
        humidity: (optional uint), ;; Humidity percentage * 100
        timestamp: uint,
        location: (optional (string-ascii 100)),
        recorded-by: principal,
        is-critical: bool ;; Flag for out-of-range readings
    }
)

(define-map temperature-devices
    { device-id: uint }
    {
        device-address: (string-ascii 50), ;; MAC address or unique identifier
        device-name: (string-ascii 100),
        min-temp: int, ;; Minimum acceptable temperature
        max-temp: int, ;; Maximum acceptable temperature
        owner: principal,
        is-active: bool,
        created-at: uint,
        last-reading: (optional uint)
    }
)

(define-map device-authorizations
    { device-id: uint, authorized-user: principal }
    { authorized-at: uint, authorized-by: principal }
)

(define-map waybill-temperature-summary
    { waybill-id: uint }
    {
        total-readings: uint,
        critical-readings: uint,
        avg-temperature: (optional int),
        min-temperature: (optional int),
        max-temperature: (optional int),
        first-reading-time: (optional uint),
        last-reading-time: (optional uint)
    }
)

;; Private Functions
(define-private (is-device-authorized (device-id uint) (user principal))
    (or 
        (is-eq user contract-owner)
        (is-some (map-get? device-authorizations { device-id: device-id, authorized-user: user }))
        (match (map-get? temperature-devices { device-id: device-id })
            device-info (is-eq user (get owner device-info))
            false
        )
    )
)

(define-private (is-temperature-critical (temp int) (device-id uint))
    (match (map-get? temperature-devices { device-id: device-id })
        device-info 
            (or 
                (< temp (get min-temp device-info))
                (> temp (get max-temp device-info))
            )
        true ;; If device not found, consider critical
    )
)

(define-private (update-waybill-summary (waybill-id uint) (temperature int) (reading-time uint))
    (let 
        (
            (current-summary (default-to
                {
                    total-readings: u0,
                    critical-readings: u0,
                    avg-temperature: none,
                    min-temperature: none,
                    max-temperature: none,
                    first-reading-time: none,
                    last-reading-time: none
                }
                (map-get? waybill-temperature-summary { waybill-id: waybill-id })
            ))
            (new-total (+ (get total-readings current-summary) u1))
            (new-min (match (get min-temperature current-summary)
                current-min (if (< temperature current-min) temperature current-min)
                temperature
            ))
            (new-max (match (get max-temperature current-summary)
                current-max (if (> temperature current-max) temperature current-max)
                temperature
            ))
        )
        (map-set waybill-temperature-summary
            { waybill-id: waybill-id }
            (merge current-summary {
                total-readings: new-total,
                min-temperature: (some new-min),
                max-temperature: (some new-max),
                first-reading-time: (if (is-none (get first-reading-time current-summary))
                    (some reading-time)
                    (get first-reading-time current-summary)
                ),
                last-reading-time: (some reading-time)
            })
        )
    )
)

;; Public Functions

;; Register a new temperature monitoring device
(define-public (register-device (device-address (string-ascii 50)) 
                               (device-name (string-ascii 100))
                               (min-temp int)
                               (max-temp int))
    (let 
        (
            (device-id (var-get next-device-id))
        )
        (asserts! (>= max-temp min-temp) err-invalid-range)
        (map-set temperature-devices
            { device-id: device-id }
            {
                device-address: device-address,
                device-name: device-name,
                min-temp: min-temp,
                max-temp: max-temp,
                owner: tx-sender,
                is-active: true,
                created-at: stacks-block-height,
                last-reading: none
            }
        )
        (var-set next-device-id (+ device-id u1))
        (ok device-id)
    )
)

;; Authorize a user to record readings for a device
(define-public (authorize-user (device-id uint) (user principal))
    (let 
        (
            (device-info (unwrap! (map-get? temperature-devices { device-id: device-id }) err-device-not-found))
        )
        (asserts! (is-eq tx-sender (get owner device-info)) err-unauthorized)
        (map-set device-authorizations
            { device-id: device-id, authorized-user: user }
            { authorized-at: stacks-block-height, authorized-by: tx-sender }
        )
        (ok true)
    )
)

;; Record a temperature reading
(define-public (record-temperature (device-id uint)
                                  (waybill-id (optional uint))
                                  (temperature int)
                                  (humidity (optional uint))
                                  (location (optional (string-ascii 100))))
    (let 
        (
            (reading-id (var-get next-reading-id))
            (is-critical (is-temperature-critical temperature device-id))
        )
        (asserts! (is-device-authorized device-id tx-sender) err-unauthorized)
        (asserts! (and (>= temperature -5000) (<= temperature 10000)) err-invalid-temperature) ;; -50C to 100C
        
        ;; Record the reading
        (map-set temperature-readings
            { reading-id: reading-id }
            {
                device-id: device-id,
                waybill-id: waybill-id,
                temperature: temperature,
                humidity: humidity,
                timestamp: stacks-block-height,
                location: location,
                recorded-by: tx-sender,
                is-critical: is-critical
            }
        )
        
        ;; Update device last reading
        (match (map-get? temperature-devices { device-id: device-id })
            device-info (map-set temperature-devices
                { device-id: device-id }
                (merge device-info { last-reading: (some reading-id) })
            )
            false
        )
        
        ;; Update waybill summary if applicable
        (match waybill-id
            wb-id (update-waybill-summary wb-id temperature stacks-block-height)
            true
        )
        
        (var-set next-reading-id (+ reading-id u1))
        (ok reading-id)
    )
)

;; Batch record multiple temperature readings
(define-public (batch-record-temperatures (readings (list 20 {device-id: uint, waybill-id: (optional uint), temperature: int, humidity: (optional uint), location: (optional (string-ascii 100))})))
    (fold record-single-reading readings (ok (list)))
)

(define-private (record-single-reading (reading {device-id: uint, waybill-id: (optional uint), temperature: int, humidity: (optional uint), location: (optional (string-ascii 100))}) (acc (response (list 20 uint) uint)))
    (match acc
        success-list 
            (match (record-temperature 
                (get device-id reading) 
                (get waybill-id reading) 
                (get temperature reading) 
                (get humidity reading) 
                (get location reading))
                reading-id (ok (unwrap-panic (as-max-len? (append success-list reading-id) u20)))
                error (err error)
            )
        error (err error)
    )
)

;; Deactivate a device
(define-public (deactivate-device (device-id uint))
    (let 
        (
            (device-info (unwrap! (map-get? temperature-devices { device-id: device-id }) err-device-not-found))
        )
        (asserts! (is-eq tx-sender (get owner device-info)) err-unauthorized)
        (map-set temperature-devices
            { device-id: device-id }
            (merge device-info { is-active: false })
        )
        (ok true)
    )
)

;; Read-only Functions

;; Get temperature reading by ID
(define-read-only (get-temperature-reading (reading-id uint))
    (map-get? temperature-readings { reading-id: reading-id })
)

;; Get device information
(define-read-only (get-device-info (device-id uint))
    (map-get? temperature-devices { device-id: device-id })
)

;; Get waybill temperature summary
(define-read-only (get-waybill-temperature-summary (waybill-id uint))
    (map-get? waybill-temperature-summary { waybill-id: waybill-id })
)

;; Check if user is authorized for device
(define-read-only (is-user-authorized (device-id uint) (user principal))
    (is-device-authorized device-id user)
)

;; Get critical readings for a waybill (simplified - returns count)
(define-read-only (get-critical-readings-count (waybill-id uint))
    (match (map-get? waybill-temperature-summary { waybill-id: waybill-id })
        summary (some (get critical-readings summary))
        none
    )
)

;; Get current reading and device IDs
(define-read-only (get-next-reading-id)
    (var-get next-reading-id)
)

(define-read-only (get-next-device-id)
    (var-get next-device-id)
)
