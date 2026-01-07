;; HydroDAO - Blockchain Irrigation Network Smart Contract
;; Manages shared water resources fairly through decentralized governance

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-STAKE u1000000) ;; 1 STX minimum stake
(define-constant VOTING-PERIOD u1440) ;; 24 hours in blocks (10 min blocks)
(define-constant QUORUM-THRESHOLD u51) ;; 51% required for proposal passage
(define-constant MAX-WATER-PER-DAY u10000) ;; Maximum water units per day
(define-constant EMERGENCY-RESERVE-THRESHOLD u20) ;; 20% reserve threshold for emergency

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-MEMBER-NOT-FOUND (err u102))
(define-constant ERR-MEMBER-EXISTS (err u103))
(define-constant ERR-INSUFFICIENT-STAKE (err u104))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u105))
(define-constant ERR-VOTING-ENDED (err u106))
(define-constant ERR-VOTING-ACTIVE (err u107))
(define-constant ERR-INSUFFICIENT-VOTES (err u108))
(define-constant ERR-ALREADY-VOTED (err u109))
(define-constant ERR-INSUFFICIENT-WATER (err u110))
(define-constant ERR-ALLOCATION-EXCEEDED (err u111))
(define-constant ERR-INVALID-PROPOSAL-TYPE (err u112))

;; Data variables
(define-data-var total-water-reserves uint u100000) ;; Total water in system
(define-data-var total-members uint u0)
(define-data-var total-stakes uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var daily-allocation-rate uint u100) ;; Base allocation per stake unit

;; Member data structure
(define-map members
  principal
  {
    stake-amount: uint,
    join-block: uint,
    water-used-today: uint,
    last-allocation-block: uint,
    total-water-used: uint,
    active: bool
  }
)

;; Water allocation tracking
(define-map daily-allocations
  { member: principal, day: uint }
  {
    allocated: uint,
    used: uint,
    allocation-block: uint
  }
)

;; Governance proposals
(define-map proposals
  uint
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    proposal-type: (string-ascii 20),
    amount: uint,
    target: (optional principal),
    start-block: uint,
    end-block: uint,
    yes-votes: uint,
    no-votes: uint,
    total-voting-power: uint,
    executed: bool,
    passed: bool
  }
)

;; Vote tracking
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    block-height: uint
  }
)

;; Water usage history
(define-map usage-history
  { member: principal, block: uint }
  {
    amount: uint,
    timestamp: uint,
    allocation-type: (string-ascii 20)
  }
)

;; Emergency allocation tracking
(define-map emergency-allocations
  principal
  {
    total-emergency-used: uint,
    last-emergency-block: uint,
    emergency-count: uint
  }
)

;; Helper functions

;; Get current day based on block height
(define-private (get-current-day)
  (/ stacks-block-height u1440) ;; Blocks per day
)

;; Calculate voting power based on stake
(define-private (calculate-voting-power (stake-amount uint))
  (/ (* stake-amount u100) (var-get total-stakes))
)

;; Check if member exists and is active
(define-private (is-active-member (member principal))
  (match (map-get? members member)
    member-data (get active member-data)
    false
  )
)

;; Get member stake amount
(define-private (get-member-stake (member principal))
  (match (map-get? members member)
    member-data (get stake-amount member-data)
    u0
  )
)

;; Calculate daily water allowance based on stake
(define-private (calculate-daily-allowance (stake-amount uint))
  (let (
    (base-allowance (/ (* stake-amount (var-get daily-allocation-rate)) u100))
    (min-allowance u50)
    (max-allowance u500)
  )
    (if (< base-allowance min-allowance)
      min-allowance
      (if (> base-allowance max-allowance)
        max-allowance
        base-allowance
      )
    )
  )
)

;; Check if enough water reserves for allocation
(define-private (sufficient-reserves? (amount uint))
  (>= (var-get total-water-reserves) amount)
)

;; Public functions

;; Register as a new member
(define-public (register-member (stake-amount uint))
  (let (
    (member-exists (is-some (map-get? members tx-sender)))
  )
    (asserts! (not member-exists) ERR-MEMBER-EXISTS)
    (asserts! (>= stake-amount MIN-STAKE) ERR-INSUFFICIENT-STAKE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Add member to map
    (map-set members tx-sender {
      stake-amount: stake-amount,
      join-block: stacks-block-height,
      water-used-today: u0,
      last-allocation-block: u0,
      total-water-used: u0,
      active: true
    })
    
    ;; Update totals
    (var-set total-members (+ (var-get total-members) u1))
    (var-set total-stakes (+ (var-get total-stakes) stake-amount))
    
    (ok true)
  )
)

;; Create a governance proposal
(define-public (create-proposal (title (string-ascii 100)) (description (string-ascii 500)) 
                              (proposal-type (string-ascii 20)) (amount uint) (target (optional principal)))
  (let (
    (proposal-id (+ (var-get proposal-counter) u1))
    (end-block (+ stacks-block-height VOTING-PERIOD))
    (member-stake (get-member-stake tx-sender))
  )
    (asserts! (is-active-member tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> member-stake u0) ERR-INSUFFICIENT-STAKE)
    
    (map-set proposals proposal-id {
      proposer: tx-sender,
      title: title,
      description: description,
      proposal-type: proposal-type,
      amount: amount,
      target: target,
      start-block: stacks-block-height,
      end-block: end-block,
      yes-votes: u0,
      no-votes: u0,
      total-voting-power: u0,
      executed: false,
      passed: false
    })
    
    (var-set proposal-counter proposal-id)
    (ok proposal-id)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (voter-stake (get-member-stake tx-sender))
    (voting-power (calculate-voting-power voter-stake))
    (already-voted (is-some (map-get? votes { proposal-id: proposal-id, voter: tx-sender })))
  )
    (asserts! (is-active-member tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (< stacks-block-height (get end-block proposal)) ERR-VOTING-ENDED)
    (asserts! (not already-voted) ERR-ALREADY-VOTED)
    
    ;; Record vote
    (map-set votes { proposal-id: proposal-id, voter: tx-sender } {
      vote: vote,
      voting-power: voting-power,
      block-height: stacks-block-height
    })
    
    ;; Update proposal vote counts
    (map-set proposals proposal-id (merge proposal {
      yes-votes: (if vote (+ (get yes-votes proposal) voting-power) (get yes-votes proposal)),
      no-votes: (if vote (get no-votes proposal) (+ (get no-votes proposal) voting-power)),
      total-voting-power: (+ (get total-voting-power proposal) voting-power)
    }))
    
    (ok true)
  )
)

;; Execute a proposal that has passed
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (total-votes (+ (get yes-votes proposal) (get no-votes proposal)))
    (yes-percentage (if (> total-votes u0) (/ (* (get yes-votes proposal) u100) total-votes) u0))
  )
    (asserts! (>= stacks-block-height (get end-block proposal)) ERR-VOTING-ACTIVE)
    (asserts! (not (get executed proposal)) ERR-VOTING-ACTIVE)
    (asserts! (>= yes-percentage QUORUM-THRESHOLD) ERR-INSUFFICIENT-VOTES)
    
    ;; Mark as executed and passed
    (map-set proposals proposal-id (merge proposal {
      executed: true,
      passed: true
    }))
    
    ;; Execute based on proposal type
    (if (is-eq (get proposal-type proposal) "allocation")
      (execute-water-allocation (get amount proposal) (get target proposal))
      (if (is-eq (get proposal-type proposal) "rate-change")
        (begin 
          (var-set daily-allocation-rate (get amount proposal))
          (ok true)
        )
        (ok true)
      )
    )
  )
)

;; Execute water allocation from proposal
(define-private (execute-water-allocation (amount uint) (target (optional principal)))
  (match target
    recipient
      (begin
        (asserts! (sufficient-reserves? amount) ERR-INSUFFICIENT-WATER)
        (var-set total-water-reserves (- (var-get total-water-reserves) amount))
        
        ;; Update member's allocation
        (match (map-get? members recipient)
          member-data
            (begin
              (map-set members recipient (merge member-data {
                total-water-used: (+ (get total-water-used member-data) amount)
              }))
              (ok true)
            )
          ERR-MEMBER-NOT-FOUND
        )
      )
    (ok true)
  )
)

;; Request daily water allocation
(define-public (allocate-water (requested-amount uint))
  (let (
    (member-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
    (current-day (get-current-day))
    (daily-allowance (calculate-daily-allowance (get stake-amount member-data)))
    (existing-allocation (default-to { allocated: u0, used: u0, allocation-block: u0 }
                                   (map-get? daily-allocations { member: tx-sender, day: current-day })))
    (remaining-allowance (- daily-allowance (get allocated existing-allocation)))
  )
    (asserts! (get active member-data) ERR-NOT-AUTHORIZED)
    (asserts! (<= requested-amount remaining-allowance) ERR-ALLOCATION-EXCEEDED)
    (asserts! (sufficient-reserves? requested-amount) ERR-INSUFFICIENT-WATER)
    
    ;; Update water reserves
    (var-set total-water-reserves (- (var-get total-water-reserves) requested-amount))
    
    ;; Update daily allocation tracking
    (map-set daily-allocations { member: tx-sender, day: current-day } {
      allocated: (+ (get allocated existing-allocation) requested-amount),
      used: (get used existing-allocation),
      allocation-block: stacks-block-height
    })
    
    ;; Update member data
    (map-set members tx-sender (merge member-data {
      water-used-today: (+ (get water-used-today member-data) requested-amount),
      last-allocation-block: stacks-block-height,
      total-water-used: (+ (get total-water-used member-data) requested-amount)
    }))
    
    ;; Record usage history
    (map-set usage-history { member: tx-sender, block: stacks-block-height } {
      amount: requested-amount,
      timestamp: stacks-block-height,
      allocation-type: "regular"
    })
    
    (ok requested-amount)
  )
)

;; Emergency water allocation (higher limits)
(define-public (emergency-allocation (requested-amount uint) (reason (string-ascii 100)))
  (let (
    (member-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
    (emergency-data (default-to { total-emergency-used: u0, last-emergency-block: u0, emergency-count: u0 }
                                (map-get? emergency-allocations tx-sender)))
    (current-reserves-percentage (/ (* (var-get total-water-reserves) u100) u100000))
  )
    (asserts! (get active member-data) ERR-NOT-AUTHORIZED)
    (asserts! (> current-reserves-percentage EMERGENCY-RESERVE-THRESHOLD) ERR-INSUFFICIENT-WATER)
    (asserts! (sufficient-reserves? requested-amount) ERR-INSUFFICIENT-WATER)
    (asserts! (<= requested-amount u1000) ERR-ALLOCATION-EXCEEDED) ;; Max emergency allocation
    
    ;; Update water reserves
    (var-set total-water-reserves (- (var-get total-water-reserves) requested-amount))
    
    ;; Update emergency allocation tracking
    (map-set emergency-allocations tx-sender {
      total-emergency-used: (+ (get total-emergency-used emergency-data) requested-amount),
      last-emergency-block: stacks-block-height,
      emergency-count: (+ (get emergency-count emergency-data) u1)
    })
    
    ;; Update member data
    (map-set members tx-sender (merge member-data {
      total-water-used: (+ (get total-water-used member-data) requested-amount)
    }))
    
    ;; Record usage history
    (map-set usage-history { member: tx-sender, block: stacks-block-height } {
      amount: requested-amount,
      timestamp: stacks-block-height,
      allocation-type: "emergency"
    })
    
    (ok requested-amount)
  )
)

;; Record actual water usage
(define-public (record-usage (amount-used uint) (day uint))
  (let (
    (member-data (unwrap! (map-get? members tx-sender) ERR-MEMBER-NOT-FOUND))
    (allocation-data (unwrap! (map-get? daily-allocations { member: tx-sender, day: day }) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (get active member-data) ERR-NOT-AUTHORIZED)
    (asserts! (<= amount-used (get allocated allocation-data)) ERR-ALLOCATION-EXCEEDED)
    
    ;; Update daily allocation usage
    (map-set daily-allocations { member: tx-sender, day: day } (merge allocation-data {
      used: amount-used
    }))
    
    (ok true)
  )
)

;; Administrative function to add water to reserves
(define-public (add-water-reserves (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set total-water-reserves (+ (var-get total-water-reserves) amount))
    (ok true)
  )
)

;; Administrative function to update allocation rate
(define-public (update-allocation-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= new-rate u50) (<= new-rate u200)) ERR-INVALID-AMOUNT)
    (var-set daily-allocation-rate new-rate)
    (ok true)
  )
)

;; Read-only functions

;; Get member information
(define-read-only (get-member-info (member principal))
  (map-get? members member)
)

;; Get proposal information
(define-read-only (get-proposal-info (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get current water reserves
(define-read-only (get-water-reserves)
  (var-get total-water-reserves)
)

;; Get daily allocation info for member
(define-read-only (get-allocation-info (member principal) (day uint))
  (map-get? daily-allocations { member: member, day: day })
)

;; Get member's daily allowance
(define-read-only (get-daily-allowance (member principal))
  (match (map-get? members member)
    member-data (calculate-daily-allowance (get stake-amount member-data))
    u0
  )
)

;; Get usage history
(define-read-only (get-usage-history (member principal) (block uint))
  (map-get? usage-history { member: member, block: block })
)

;; Get emergency allocation info
(define-read-only (get-emergency-info (member principal))
  (map-get? emergency-allocations member)
)

;; Get vote information
(define-read-only (get-vote-info (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-members: (var-get total-members),
    total-stakes: (var-get total-stakes),
    total-water-reserves: (var-get total-water-reserves),
    daily-allocation-rate: (var-get daily-allocation-rate),
    total-proposals: (var-get proposal-counter)
  }
)

;; title: hydro-dao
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

