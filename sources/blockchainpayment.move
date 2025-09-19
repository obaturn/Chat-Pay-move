/// ChatPay Multi-Currency Payment Contract
/// Supports both fiat (NGN) and crypto (SUI, USDC) payments

module blockchainpayment::blockchainpayment {
    use std::string::{Self, String};
    
    use sui::coin::{Self, Coin};
    use sui::sui::SUI;
    use sui::balance::{Self, Balance};
    use sui::table::{Self, Table};

    

    /// Payment request structure
    public struct PaymentRequest has key, store {
        id: UID,
        requester: address,
        receiver: address,
        amount: u64,
        currency: String, // "SUI", "USDC", "NGN"
        payment_method: String, // "crypto", "bank"
        description: String,
        status: u8, // 0: pending, 1: completed, 2: cancelled
        created_at: u64,
        completed_at: u64,
        chat_id: String,
        message_id: String,
        // For fiat payments
        bank_details: String,
        // For crypto payments
        tx_hash: String,
    }

    /// Currency configuration
    public struct CurrencyConfig has key, store {
        id: UID,
        currency_code: String,
        is_crypto: bool,
        contract_address: address, // For tokens like USDC
        decimals: u8,
        min_amount: u64,
        max_amount: u64,
        fee_percentage: u64, // Fee in basis points (e.g., 25 = 0.25%)
    }

    /// User wallet information
    public struct UserWallet has key, store {
        id: UID,
        owner: address,
        sui_balance: Balance<SUI>,
        // For future token support
        supported_tokens: vector<String>,
        total_payments: u64,
        total_received: u64,
    }

    /// Main contract state
    public struct ChatPay has key, store {
        id: UID,
        admin: address,
        payment_requests: Table<ID, PaymentRequest>,
        currencies: Table<String, CurrencyConfig>,
        user_wallets: Table<address, UserWallet>,
        total_payments: u64,
        platform_fee_balance: Balance<SUI>,
    }


    // ===== ERRORS =====

    const E_NOT_AUTHORIZED: u64 = 1;
    const E_INVALID_AMOUNT: u64 = 2;
    const E_PAYMENT_NOT_FOUND: u64 = 3;
    const E_PAYMENT_ALREADY_COMPLETED: u64 = 4;
    const E_INSUFFICIENT_BALANCE: u64 = 5;
    const E_INVALID_CURRENCY: u64 = 6;
    const E_PLATFORM_FEE_TOO_HIGH: u64 = 7;

    fun init_default_currencies(chat_pay: &mut ChatPay, ctx: &mut TxContext) {
        // SUI Currency
        let sui_config = CurrencyConfig {
            id: object::new(ctx),
            currency_code: string::utf8(b"SUI"),
            is_crypto: true,
            contract_address: @0x0, // Native SUI
            decimals: 9,
            min_amount: 1000000, // 0.001 SUI
            max_amount: 1000000000000, // 1000 SUI
            fee_percentage: 25, // 0.25%
        };
        table::add(&mut chat_pay.currencies, string::utf8(b"SUI"), sui_config);

        // USDC Currency (placeholder address)
        let usdc_config = CurrencyConfig {
            id: object::new(ctx),
            currency_code: string::utf8(b"USDC"),
            is_crypto: true,
            contract_address: @0x1234567890123456789012345678901234567890, // Replace with actual USDC contract
            decimals: 6,
            min_amount: 1000000, // 1 USDC
            max_amount: 1000000000000, // 1,000,000 USDC
            fee_percentage: 25,
        };
        table::add(&mut chat_pay.currencies, string::utf8(b"USDC"), usdc_config);

        // NGN Currency (Fiat)
        let ngn_config = CurrencyConfig {
            id: object::new(ctx),
            currency_code: string::utf8(b"NGN"),
            is_crypto: false,
            contract_address: @0x0,
            decimals: 2,
            min_amount: 10000, // ₦100
            max_amount: 1000000000, // ₦10,000,000
            fee_percentage: 50, // 0.5% for fiat
        };
        table::add(&mut chat_pay.currencies, string::utf8(b"NGN"), ngn_config);
    }

    // ===== INITIALIZATION =====

    fun init_user_wallet_if_needed(
        chat_pay: &mut ChatPay,
        user: address,
        ctx: &mut TxContext
    ) {
        if (!table::contains(&chat_pay.user_wallets, user)) {
            let user_wallet = UserWallet {
                id: object::new(ctx),
                owner: user,
                sui_balance: balance::zero(),
                supported_tokens: vector::empty(),
                total_payments: 0,
                total_received: 0,
            };
            table::add(&mut chat_pay.user_wallets, user, user_wallet);
        }
    }


    fun init(ctx: &mut TxContext) {
        let admin = tx_context::sender(ctx);

        let mut chat_pay = ChatPay {
            id: object::new(ctx),
            admin,
            payment_requests: table::new(ctx),
            currencies: table::new(ctx),
            user_wallets: table::new(ctx),
            total_payments: 0,
            platform_fee_balance: balance::zero(),
        };

        // Initialize default currencies
        init_default_currencies(&mut chat_pay, ctx);

        transfer::share_object(chat_pay);
    }

    // ===== PUBLIC FUNCTIONS =====

    /// Create a new payment request
    public entry fun create_payment_request(
        chat_pay: &mut ChatPay,
        receiver: address,
        amount: u64,
        currency: String,
        payment_method: String,
        description: String,
        chat_id: String,
        message_id: String,
        bank_details: String,
        ctx: &mut TxContext
    ) {
        let requester = tx_context::sender(ctx);

        // Validate currency exists
        assert!(table::contains(&chat_pay.currencies, currency), E_INVALID_CURRENCY);

        let currency_config = table::borrow(&chat_pay.currencies, currency);

        // Validate amount
        assert!(amount >= currency_config.min_amount, E_INVALID_AMOUNT);
        assert!(amount <= currency_config.max_amount, E_INVALID_AMOUNT);

        // Create payment request
        let payment_id = object::new(ctx);
        let payment_request = PaymentRequest {
            id: payment_id,
            requester,
            receiver,
            amount,
            currency,
            payment_method,
            description,
            status: 0, // pending
            created_at: tx_context::epoch_timestamp_ms(ctx),
            completed_at: 0,
            chat_id,
            message_id,
            bank_details,
            tx_hash: string::utf8(b""),
        };

        let payment_id_copy = object::uid_to_inner(&payment_request.id);
        table::add(&mut chat_pay.payment_requests, payment_id_copy, payment_request);

        // Initialize user wallets if they don't exist
        init_user_wallet_if_needed(chat_pay, requester, ctx);
        init_user_wallet_if_needed(chat_pay, receiver, ctx);

        chat_pay.total_payments = chat_pay.total_payments + 1;

    }

    
    public entry fun complete_crypto_payment(
        chat_pay: &mut ChatPay,
        payment_id: ID,
        payment: &mut Coin<SUI>,
        ctx: &mut TxContext
    ) {
        let payer = tx_context::sender(ctx);

        assert!(table::contains(&chat_pay.payment_requests, payment_id), E_PAYMENT_NOT_FOUND);

        // Extract values we need before mutable operations
        let payment_request_ref = table::borrow(&chat_pay.payment_requests, payment_id);
        let requester = payment_request_ref.requester;
        let amount = payment_request_ref.amount;
        let currency = payment_request_ref.currency;

        assert!(payment_request_ref.status == 0, E_PAYMENT_ALREADY_COMPLETED);
        assert!(payment_request_ref.receiver == payer, E_NOT_AUTHORIZED);

        let currency_config = table::borrow(&chat_pay.currencies, currency);
        let fee_amount = (amount * currency_config.fee_percentage) / 10000;
        let receiver_amount = amount - fee_amount;

        // Transfer payment to receiver
        let receiver_payment = coin::split(payment, receiver_amount, ctx);
        transfer::public_transfer(receiver_payment, requester);

        // Transfer fee to platform
        let platform_fee = coin::split(payment, fee_amount, ctx);
        balance::join(&mut chat_pay.platform_fee_balance, coin::into_balance(platform_fee));

        // Update payment status
        let payment_request = table::borrow_mut(&mut chat_pay.payment_requests, payment_id);
        payment_request.status = 1; // completed
        payment_request.completed_at = tx_context::epoch_timestamp_ms(ctx);
        payment_request.tx_hash = string::utf8(b"crypto_tx_hash_placeholder");
    }

    /// Mark fiat payment as completed (manual verification)
    public entry fun complete_fiat_payment(
        chat_pay: &mut ChatPay,
        payment_id: ID,
        reference_id: String,
        ctx: &mut TxContext
    ) {
        let verifier = tx_context::sender(ctx);

        assert!(table::contains(&chat_pay.payment_requests, payment_id), E_PAYMENT_NOT_FOUND);

        let payment_request = table::borrow_mut(&mut chat_pay.payment_requests, payment_id);
        assert!(payment_request.status == 0, E_PAYMENT_ALREADY_COMPLETED);
        assert!(verifier == chat_pay.admin || verifier == payment_request.requester || verifier == payment_request.receiver, E_NOT_AUTHORIZED);

        // Update payment status
        payment_request.status = 1; // completed
        payment_request.completed_at = tx_context::epoch_timestamp_ms(ctx);
        payment_request.tx_hash = reference_id;
    }

    /// Cancel a payment request
    public fun cancel_payment_request(
        chat_pay: &mut ChatPay,
        payment_id: ID,
        ctx: &mut TxContext
    ) {
        let canceller = tx_context::sender(ctx);

        assert!(table::contains(&chat_pay.payment_requests, payment_id), E_PAYMENT_NOT_FOUND);

        let payment_request = table::borrow_mut(&mut chat_pay.payment_requests, payment_id);
        assert!(payment_request.status == 0, E_PAYMENT_ALREADY_COMPLETED);
        assert!(canceller == payment_request.requester || canceller == chat_pay.admin, E_NOT_AUTHORIZED);

        payment_request.status = 2; // cancelled
    }

    // ===== VIEW FUNCTIONS =====

    public fun get_payment_request(
        chat_pay: &ChatPay,
        payment_id: ID
    ): &PaymentRequest {
        assert!(table::contains(&chat_pay.payment_requests, payment_id), E_PAYMENT_NOT_FOUND);
        table::borrow(&chat_pay.payment_requests, payment_id)
    }

    public fun get_currency_config(
        chat_pay: &ChatPay,
        currency_code: String
    ): &CurrencyConfig {
        assert!(table::contains(&chat_pay.currencies, currency_code), E_INVALID_CURRENCY);
        table::borrow(&chat_pay.currencies, currency_code)
    }

    public fun get_user_wallet(
        chat_pay: &ChatPay,
        user: address
    ): &UserWallet {
        table::borrow(&chat_pay.user_wallets, user)
    }

    // ===== ADMIN FUNCTIONS =====

    /// Add new currency (admin only)
    public fun add_currency(
        chat_pay: &mut ChatPay,
        currency_code: String,
        is_crypto: bool,
        contract_address: address,
        decimals: u8,
        min_amount: u64,
        max_amount: u64,
        fee_percentage: u64,
        ctx: &mut TxContext
    ) {
        assert!(tx_context::sender(ctx) == chat_pay.admin, E_NOT_AUTHORIZED);
        assert!(fee_percentage <= 1000, E_PLATFORM_FEE_TOO_HIGH); // Max 10%

        let currency_config = CurrencyConfig {
            id: object::new(ctx),
            currency_code,
            is_crypto,
            contract_address,
            decimals,
            min_amount,
            max_amount,
            fee_percentage,
        };

        table::add(&mut chat_pay.currencies, currency_code, currency_config);

    }

    /// Withdraw platform fees (admin only)
    public fun withdraw_platform_fees(
        chat_pay: &mut ChatPay,
        ctx: &mut TxContext
    ) {
        assert!(tx_context::sender(ctx) == chat_pay.admin, E_NOT_AUTHORIZED);

        let fee_amount = balance::value(&chat_pay.platform_fee_balance);
        assert!(fee_amount > 0, E_INSUFFICIENT_BALANCE);

        let fees = balance::split(&mut chat_pay.platform_fee_balance, fee_amount);
        let fee_coin = coin::from_balance(fees, ctx);
        transfer::public_transfer(fee_coin, chat_pay.admin);
    }
}
