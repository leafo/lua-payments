
ltn12 = require "ltn12"
json = require "cjson.safe"

import encode_query_string, parse_query_string from require "lapis.util"

import encode_base64, hmac_sha256 from require "lapis.util.encoding"

request_headers = (request_opts) ->
  if request_opts and request_opts.idempotency_key
    { "Idempotency-Key": request_opts.idempotency_key }

to_hex = (str) ->
  (str\gsub ".", (c) -> string.format "%02x", c\byte!)

constant_time_equals = (a, b) ->
  return false unless #a == #b
  diff = 0
  for i=1,#a
    diff += a\byte(i) == b\byte(i) and 0 or 1

  diff == 0

class Stripe extends require "payments.base_client"
  -- Verifies the Stripe-Signature header of a webhook request. body must be
  -- the raw request body. Returns true, or nil and one of: missing, malformed,
  -- mismatch, stale
  @verify_webhook_signature: (body, signature_header, secret, tolerance=300) =>
    assert secret, "missing webhook secret"

    unless type(signature_header) == "string"
      return nil, "missing"

    local timestamp
    signatures = {}

    for part in signature_header\gmatch "[^,]+"
      key, value = part\match "^%s*([^=]+)=(.-)%s*$"
      switch key
        when "t"
          timestamp = value
        when "v1"
          table.insert signatures, value

    unless timestamp and next signatures
      return nil, "malformed"

    expected = to_hex hmac_sha256 secret, "#{timestamp}.#{body}"

    -- Stripe includes a v1 signature for every active secret while one is
    -- being rolled, any of them may be ours
    matched = false
    for signature in *signatures
      if constant_time_equals signature, expected
        matched = true

    unless matched
      return nil, "mismatch"

    timestamp = tonumber timestamp
    unless timestamp and math.abs(os.time! - timestamp) <= tolerance
      return nil, "stale"

    true

  api_url: "https://api.stripe.com/v1/"

  resource = (name, resource_opts={}) ->
    singular = resource_opts.singular or name\gsub "s$", ""
    api_path = resource_opts.path or name

    list_method = "list_#{name}"

    unless resource_opts.get == false
      @__base[list_method] or= (...) =>
        @_request "GET", api_path, ...

      @__base["each_#{singular}"] or= (...) =>
        @_iterate_resource @[list_method], ...

      @__base["get_#{singular}"] or= (id, ...) =>
        @_request "GET", "#{api_path}/#{id}", ...

    unless resource_opts.edit == false
      @__base["update_#{singular}"] or= (id, opts, ...) =>
        if resource_opts.update
          opts = resource_opts.update @, opts

        @_request "POST", "#{api_path}/#{id}", opts, ...

      @__base["delete_#{singular}"] or= (id) =>
        @_request "DELETE", "#{api_path}/#{id}"

      @__base["create_#{singular}"] or= (opts, ...) =>
        if resource_opts.create
          opts = resource_opts.create @, opts

        @_request "POST", api_path, opts, ...

  new: (opts) =>
    @client_id = assert opts.client_id, "missing client id"
    @client_secret = assert opts.client_secret, "missing client secret"
    @publishable_key = opts.publishable_key
    @stripe_account_id = opts.stripe_account_id
    @stripe_version = opts.stripe_version
    super opts

  for_account_id: (account_id) =>
    out = Stripe {
      client_id: @client_id
      client_secret: @client_secret
      publishable_key: @publishable_key
      stripe_account_id: account_id
      stripe_version: @stripe_version
      http_provider: @http_provider
    }

    out.http = @http

    out

  calculate_fee: (currency, transactions_count, amount, medium) =>
    switch medium
      when "default"
        -- 2.9% + $0.30 per transaction
        -- https://stripe.com/us/pricing
        transactions_count * 30 + math.floor(amount * 0.029)
      when "bitcoin"
        -- 0.5% per transaction, no other fee
        -- https://stripe.com/bitcoin
        math.floor(amount * 0.005)
      else
        error "don't know how to calculate stripe fee for medium #{medium}"

  -- opts.state is returned unchanged on the redirect back, the caller must
  -- verify it matches to prevent linking an attacker's account via CSRF
  connect_url: (opts) =>
    "https://connect.stripe.com/oauth/authorize?" .. encode_query_string {
      response_type: "code"
      scope: "read_write"
      client_id: @client_id
      state: opts and opts.state
    }

  -- converts auth code into access token
  -- Returns:
  -- {
  --   "access_token": "sk_test_xxx",
  --   "livemode": false,
  --   "refresh_token": "rt_xxx",
  --   "token_type": "bearer",
  --   "stripe_publishable_key": "pk_test_xxx",
  --   "stripe_user_id": "acct_xxx",
  --   "scope": "read_only"
  -- }
  oauth_token: (code) =>
    out = {}

    parse_url = require("socket.url").parse

    body = encode_query_string {
      :code
      client_secret: @client_secret
      grant_type: "authorization_code"
    }

    connect_url = "https://connect.stripe.com/oauth/token"

    success, status = @http!.request {
      url: connect_url
      method: "POST"
      sink: ltn12.sink.table out
      headers: {
        "Host": assert parse_url(connect_url).host, "failed to get host"
        "Content-Type": "application/x-www-form-urlencoded"
        "Content-length": body and tostring(#body) or nil
      }

      source: ltn12.source.string body
      protocol: @http_provider == "ssl.https" and "sslv23" or nil
    }

    unless success
      return nil, "http request failed: #{status}"

    out = table.concat out

    unless status == 200
      return nil, "got status #{status}: #{out}"

    @_decode_response out, status

  -- revokes the platform's access to a connected account
  deauthorize: (stripe_user_id) =>
    out = {}

    parse_url = require("socket.url").parse

    body = encode_query_string {
      client_id: @client_id
      stripe_user_id: assert stripe_user_id, "missing stripe_user_id"
    }

    connect_url = "https://connect.stripe.com/oauth/deauthorize"

    success, status = @http!.request {
      url: connect_url
      method: "POST"
      sink: ltn12.sink.table out
      headers: {
        "Host": assert parse_url(connect_url).host, "failed to get host"
        "Authorization": "Basic " .. encode_base64 @client_secret .. ":"
        "Content-Type": "application/x-www-form-urlencoded"
        "Content-length": tostring #body
      }

      source: ltn12.source.string body
      protocol: @http_provider == "ssl.https" and "sslv23" or nil
    }

    unless success
      return nil, "http request failed: #{status}"

    res, err = @_decode_response table.concat(out), status
    return nil, err unless res

    -- oauth endpoints return error as a string code, not an object
    if res.error
      return nil, res.error_description or res.error, res, status

    res, status

  _request: (method, path, params, access_token=@client_secret, more_headers) =>
    out = {}

    params = if params
      {k, tostring v for k,v in pairs params}

    body = if method != "GET"
      params and encode_query_string params

    parse_url = require("socket.url").parse

    headers = {
      "Host": assert parse_url(@api_url).host, "failed to get host"
      "Authorization": "Basic " .. encode_base64 access_token .. ":"
      "Content-Type": "application/x-www-form-urlencoded"
      "Content-length": body and tostring(#body) or nil
      "Stripe-Account": @stripe_account_id
      "Stripe-Version": @stripe_version
    }

    if more_headers
      for k,v in pairs more_headers
        headers[k] = v

    url = @api_url .. path
    if method == "GET" and params
      url ..= "?#{encode_query_string params}"

    success, status = @http!.request {
      :url
      :method
      :headers
      sink: ltn12.sink.table out
      source: body and ltn12.source.string(body) or nil

      protocol: @http_provider == "ssl.https" and "sslv23" or nil
    }

    unless success
      return nil, "http request failed: #{status}"

    res, err = @_decode_response table.concat(out), status
    return nil, err unless res

    @_format_response res, status

  _decode_response: (body, status) =>
    res = json.decode body
    unless type(res) == "table"
      return nil, "invalid response (status #{status}): #{body\sub 1, 200}"

    res

  _format_response: (res, status) =>
    if res.error
      nil, res.error.message, res, status
    else
      res, status

  _iterate_resource: (method, opts) =>
    last_id = opts and opts.starting_after

    coroutine.wrap ->
      while true
        iteration_opts = {
          limit: 50
          starting_after: last_id
        }

        if opts
          for k, v in pairs opts
            continue if k == "starting_after" -- don't copy over initial starting point
            iteration_opts[k] = v

        items = assert method @, iteration_opts

        for a in *items.data
          last_id = a.id
          coroutine.yield a

        break unless items.has_more
        break unless last_id

  resource "accounts", {
    create: (opts) =>
      opts.managed = true if opts.managed == nil
      assert opts.country, "missing country"
      assert opts.email, "missing country"

      opts
  }

  resource "customers"

  resource "charges"
  resource "disputes", edit: false
  resource "refunds", edit: false
  resource "transfers", edit: false
  resource "balance_transactions", edit: false, path: "balance/history"
  resource "application_fees", edit: false
  resource "events", edit: false
  resource "bitcoin_receivers", edit: false, path: "bitcoin/receivers"

  resource "products"
  resource "plans"
  resource "subscriptions"
  resource "invoices", edit: false
  resource "upcoming_invoices", edit: false, path: "invoices/upcoming"
  resource "coupons"

  -- NOTE: this is deprecated method, use the create_charge method part of the charges resource
  -- NOTE: how fee is renamed to application_fee
  -- NOTE: how access_token is extracted
  -- charge a card with amount cents
  charge: (opts) =>
    {
      :access_token, :card, :customer, :source, :amount, :currency,
      :description, :fee
    } = opts

    assert tonumber(amount), "missing amount"

    application_fee = if fee and fee > 0 then fee

    @_request "POST", "charges", {
      :card, :customer, :source, :amount, :description, :currency,
      :application_fee
    }, access_token

  create_card: (customer_id, opts) =>
    @_request "POST", "customers/#{customer_id}/sources", opts

  update_card: (customer_id, card_id, opts) =>
    @_request "POST", "customers/#{customer_id}/sources/#{card_id}", opts

  get_card: (customer_id, card_id, opts) =>
    @_request "GET", "customers/#{customer_id}/sources/#{card_id}", opts

  delete_customer_card: (customer_id, card_id, opts) =>
    @_request "DELETE", "customers/#{customer_id}/sources/#{card_id}", opts

  get_token: (token_id) =>
    @_request "GET", "tokens/#{token_id}"

  refund_charge: (charge_id, refund_params, request_opts) =>
    params = { charge: charge_id }

    if refund_params
      for k, v in pairs refund_params
        params[k] = v

    @_request "POST", "refunds", params, nil, request_headers request_opts

  refund_payment_intent: (payment_intent_id, refund_params, request_opts) =>
    params = { payment_intent: payment_intent_id }

    if refund_params
      for k, v in pairs refund_params
        params[k] = v

    @_request "POST", "refunds", params, nil, request_headers request_opts

  mark_fraud: (charge_id) =>
    @_request "POST", "charges/#{charge_id}", {
      "fraud_details[user_report]": "fraudulent"
    }

  transfer: (destination, currency, amount, request_opts) =>
    assert "USD" == currency, "usd only for now"
    assert tonumber(amount), "invalid amount"

    @_request "POST", "transfers", {
      :destination
      :currency
      :amount
    }, nil, request_headers request_opts

  -- this is just for development to fill the test account
  fill_test_balance: (amount=50000) =>
    assert @client_secret\match("^sk_test_"), "can only fill account in test"

    @_request "POST", "charges", {
      :amount
      currency: "USD"
      "source[object]": "card"
      "source[number]": "4000000000000077"
      "source[exp_month]": "2"
      "source[exp_year]": "22"
    }

  get_balance: =>
    @_request "GET", "balance"

  create_checkout_session: (opts) =>
    @_request "POST", "checkout/sessions", opts

  get_checkout_session: (session_id, opts) =>
    @_request "GET", "checkout/sessions/#{session_id}", opts

  -- https://stripe.com/docs/api/payment_intents
  list_payment_intents: (opts, ...) =>
    @_request "GET", "payment_intents", opts, ...

  get_payment_intent: (payment_intent_id, opts, ...) =>
    @_request "GET", "payment_intents/#{payment_intent_id}", opts, ...

  create_payment_intent: (opts, ...) =>
    @_request "POST", "payment_intents", opts, ...

  update_payment_intent: (payment_intent_id, opts, ...) =>
    @_request "POST", "payment_intents/#{payment_intent_id}", opts, ...

  confirm_payment_intent: (payment_intent_id, opts, ...) =>
    @_request "POST", "payment_intents/#{payment_intent_id}/confirm", opts, ...

  capture_payment_intent: (payment_intent_id, opts, ...) =>
    @_request "POST", "payment_intents/#{payment_intent_id}/capture", opts, ...

  cancel_payment_intent: (payment_intent_id, opts, ...) =>
    @_request "POST", "payment_intents/#{payment_intent_id}/cancel", opts, ...

  -- https://stripe.com/docs/api/setup_intents
  list_setup_intents: (opts, ...) =>
    @_request "GET", "setup_intents", opts, ...

  get_setup_intent: (setup_intent_id, opts, ...) =>
    @_request "GET", "setup_intents/#{setup_intent_id}", opts, ...

  create_setup_intent: (opts, ...) =>
    @_request "POST", "setup_intents", opts, ...

  update_setup_intent: (setup_intent_id, opts, ...) =>
    @_request "POST", "setup_intents/#{setup_intent_id}", opts, ...

  confirm_setup_intent: (setup_intent_id, opts, ...) =>
    @_request "POST", "setup_intents/#{setup_intent_id}/confirm", opts, ...

  cancel_setup_intent: (setup_intent_id, opts, ...) =>
    @_request "POST", "setup_intents/#{setup_intent_id}/cancel", opts, ...

  -- https://stripe.com/docs/api/payment_methods
  get_payment_method: (payment_method_id, opts, ...) =>
    @_request "GET", "payment_methods/#{payment_method_id}", opts, ...

  update_payment_method: (payment_method_id, opts, ...) =>
    @_request "POST", "payment_methods/#{payment_method_id}", opts, ...

  list_customer_payment_methods: (customer_id, opts, ...) =>
    @_request "GET", "customers/#{customer_id}/payment_methods", opts, ...

  attach_payment_method: (payment_method_id, customer_id, ...) =>
    @_request "POST", "payment_methods/#{payment_method_id}/attach", {
      customer: customer_id
    }, ...

  detach_payment_method: (payment_method_id, ...) =>
    @_request "POST", "payment_methods/#{payment_method_id}/detach", nil, ...

  -- https://stripe.com/docs/api/confirmation_tokens
  get_confirmation_token: (confirmation_token_id, opts, ...) =>
    @_request "GET", "confirmation_tokens/#{confirmation_token_id}", opts, ...

  -- https://docs.stripe.com/search, the query uses Stripe's search query
  -- language. Fetch the next page by passing the result's next_page as page
  search_charges: (query, opts, ...) =>
    params = { query: assert query, "missing query" }

    if opts
      for k, v in pairs opts
        params[k] = v

    @_request "GET", "charges/search", params, ...

  -- this appears to be an undocumented api: https://stripe.com/docs/search-beta/api-details
  search: (...) =>
    @_request "GET", "search", ...

{ :Stripe }
