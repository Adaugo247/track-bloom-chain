;; TrackBloom Chain - Product Recall Management Smart Contract

;; Error Constants
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-PRODUCT (err u101))
(define-constant ERR-ALREADY-RECALLED (err u102))
(define-constant ERR-INVALID-SUPPLIER (err u103))
(define-constant ERR-INSUFFICIENT-TOKENS (err u104))
(define-constant ERR-INVALID-RECALL-STATUS (err u105))
(define-constant ERR-CONTAMINATION-THRESHOLD (err u106))
(define-constant ERR-INVALID-COMPLIANCE-SCORE (err u107))
(define-constant ERR-SUPPLIER-QUARANTINED (err u108))
(define-constant ERR-INVALID-BLOOM-FILTER (err u109))
(define-constant ERR-NOTIFICATION-FAILED (err u110))
(define-constant ERR-INVALID-REPUTATION (err u111))
(define-constant ERR-AUDIT-REQUIRED (err u112))

;; Contract Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant TRANSPARENCY-TOKEN-REWARD u1000)
(define-constant COMPLIANCE-TOKEN-REWARD u500)
(define-constant CONTAMINATION-THRESHOLD u75)
(define-constant MIN-COMPLIANCE-SCORE u60)

;; Data Variables
(define-data-var contract-active bool true)
(define-data-var total-recalls uint u0)
(define-data-var recall-counter uint u0)
(define-data-var bloom-filter-hash (buff 32) 0x00)
(define-data-var ml-model-version uint u1)
(define-data-var governance-threshold uint u3)

;; Data Maps
(define-map products
  { product-id: (string-ascii 64) }
  {
    supplier: principal,
    category: (string-ascii 32),
    manufacture-date: uint,
    batch-id: (string-ascii 32),
    is-recalled: bool,
    recall-id: (optional uint),
    authenticity-verified: bool,
    bloom-hash: (buff 32)
  }
)

(define-map recalls
  { recall-id: uint }
  {
    product-ids: (list 100 (string-ascii 64)),
    initiator: principal,
    recall-type: (string-ascii 32),
    severity-level: uint,
    contamination-score: uint,
    timestamp: uint,
    status: (string-ascii 16),
    affected-suppliers: (list 50 principal),
    notification-count: uint,
    is-automated: bool
  }
)

(define-map suppliers
  { supplier-address: principal }
  {
    name: (string-ascii 128),
    reputation-score: uint,
    compliance-score: uint,
    total-products: uint,
    recall-count: uint,
    is-quarantined: bool,
    quarantine-end: (optional uint),
    transparency-tokens: uint,
    compliance-tokens: uint
  }
)

(define-map contamination-patterns
  { pattern-id: (string-ascii 64) }
  {
    supplier-count: uint,
    contamination-level: uint,
    detection-timestamp: uint,
    ml-confidence: uint,
    auto-trigger: bool
  }
)

(define-map stakeholder-notifications
  { notification-id: uint, recipient: principal }
  {
    recall-id: uint,
    message-hash: (buff 32),
    timestamp: uint,
    acknowledged: bool,
    cascade-level: uint
  }
)

(define-map compliance-audits
  { audit-id: uint }
  {
    target-supplier: principal,
    auditor: principal,
    score: uint,
    timestamp: uint,
    proof-hash: (buff 32),
    passed: bool
  }
)

(define-map governance-votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool,
    timestamp: uint,
    weight: uint
  }
)

;; Authorization Functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-authorized-supplier (supplier principal))
  (match (map-get? suppliers { supplier-address: supplier })
    supplier-data (not (get is-quarantined supplier-data))
    false
  )
)

(define-private (is-valid-product (product-id (string-ascii 64)))
  (is-some (map-get? products { product-id: product-id }))
)

;; Owner/Admin Functions
(define-public (initialize-contract (initial-bloom-hash (buff 32)))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (var-set bloom-filter-hash initial-bloom-hash)
    (ok true)
  )
)

(define-public (update-ml-model (new-version uint))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (var-set ml-model-version new-version)
    (ok true)
  )
)

(define-public (quarantine-supplier (supplier principal) (duration uint))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (asserts! (is-some (map-get? suppliers { supplier-address: supplier })) ERR-INVALID-SUPPLIER)
    (map-set suppliers
      { supplier-address: supplier }
      (merge
        (unwrap! (map-get? suppliers { supplier-address: supplier }) ERR-INVALID-SUPPLIER)
        {
          is-quarantined: true,
          quarantine-end: (some (+ block-height duration))
        }
      )
    )
    (ok true)
  )
)

;; Public Functions
(define-public (register-supplier (name (string-ascii 128)))
  (let
    (
      (supplier-data {
        name: name,
        reputation-score: u100,
        compliance-score: u100,
        total-products: u0,
        recall-count: u0,
        is-quarantined: false,
        quarantine-end: none,
        transparency-tokens: u0,
        compliance-tokens: u0
      })
    )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (map-set suppliers { supplier-address: tx-sender } supplier-data)
    (ok true)
  )
)

(define-public (register-product 
    (product-id (string-ascii 64))
    (category (string-ascii 32))
    (batch-id (string-ascii 32))
    (bloom-hash (buff 32)))
  (let
    (
      (product-data {
        supplier: tx-sender,
        category: category,
        manufacture-date: block-height,
        batch-id: batch-id,
        is-recalled: false,
        recall-id: none,
        authenticity-verified: false,
        bloom-hash: bloom-hash
      })
    )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (is-authorized-supplier tx-sender) ERR-SUPPLIER-QUARANTINED)
    (asserts! (is-none (map-get? products { product-id: product-id })) ERR-INVALID-PRODUCT)
    
    (map-set products { product-id: product-id } product-data)
    
    ;; Update supplier product count
    (match (map-get? suppliers { supplier-address: tx-sender })
      supplier-data
      (map-set suppliers
        { supplier-address: tx-sender }
        (merge supplier-data { total-products: (+ (get total-products supplier-data) u1) })
      )
      false
    )
    (ok true)
  )
)

(define-public (initiate-recall
    (product-ids (list 100 (string-ascii 64)))
    (recall-type (string-ascii 32))
    (severity-level uint))
  (let
    (
      (new-recall-id (+ (var-get recall-counter) u1))
      (recall-data {
        product-ids: product-ids,
        initiator: tx-sender,
        recall-type: recall-type,
        severity-level: severity-level,
        contamination-score: u0,
        timestamp: block-height,
        status: "ACTIVE",
        affected-suppliers: (list),
        notification-count: u0,
        is-automated: false
      })
    )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (is-authorized-supplier tx-sender) ERR-SUPPLIER-QUARANTINED)
    (asserts! (> severity-level u0) ERR-INVALID-RECALL-STATUS)
    (asserts! (<= severity-level u5) ERR-INVALID-RECALL-STATUS)
    
    ;; Validate all products exist and belong to authorized suppliers
    (asserts! (validate-product-list product-ids) ERR-INVALID-PRODUCT)
    
    (var-set recall-counter new-recall-id)
    (var-set total-recalls (+ (var-get total-recalls) u1))
    (map-set recalls { recall-id: new-recall-id } recall-data)
    
    ;; Mark products as recalled
    (mark-products-recalled product-ids new-recall-id)
    
    ;; Reward transparency tokens
    (reward-transparency-tokens tx-sender)
    
    (ok new-recall-id)
  )
)

(define-public (automated-recall-trigger
    (pattern-id (string-ascii 64))
    (affected-products (list 100 (string-ascii 64)))
    (contamination-level uint))
  (let
    (
      (new-recall-id (+ (var-get recall-counter) u1))
    )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (>= contamination-level CONTAMINATION-THRESHOLD) ERR-CONTAMINATION-THRESHOLD)
    
    (var-set recall-counter new-recall-id)
    (map-set recalls
      { recall-id: new-recall-id }
      {
        product-ids: affected-products,
        initiator: CONTRACT-OWNER,
        recall-type: "AUTOMATED",
        severity-level: u4,
        contamination-score: contamination-level,
        timestamp: block-height,
        status: "ACTIVE",
        affected-suppliers: (list),
        notification-count: u0,
        is-automated: true
      }
    )
    
    ;; Record contamination pattern
    (map-set contamination-patterns
      { pattern-id: pattern-id }
      {
        supplier-count: (len affected-products),
        contamination-level: contamination-level,
        detection-timestamp: block-height,
        ml-confidence: u85,
        auto-trigger: true
      }
    )
    
    (mark-products-recalled affected-products new-recall-id)
    (ok new-recall-id)
  )
)

(define-public (verify-product-authenticity (product-id (string-ascii 64)) (verification-proof (buff 32)))
  (let
    (
      (product-data (unwrap! (map-get? products { product-id: product-id }) ERR-INVALID-PRODUCT))
    )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (is-authorized-supplier tx-sender) ERR-SUPPLIER-QUARANTINED)
    
    ;; Verify bloom filter proof
    (asserts! (verify-bloom-filter verification-proof (get bloom-hash product-data))