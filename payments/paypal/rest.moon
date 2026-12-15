
json = require "cjson"
ltn12 = require "ltn12"

import format_price, extend from require "payments.paypal.helpers"

import encode_query_string from require "lapis.util"

import concat from table

-- parts: array of {name:, content:, filename:, content_type:}
encode_multipart = (parts) ->
  for part in *parts
    assert type(part.content) == "string", "multipart part content must be a string"
    assert type(part.name) == "string" and not part.name\find('[\r\n"\\]'), "invalid multipart name"
    if part.filename
      assert type(part.filename) == "string" and not part.filename\find('[\r\n"\\]'), "invalid multipart filename"
    if part.content_type
      assert type(part.content_type) == "string" and not part.content_type\find("[\r\n]"), "invalid multipart content type"

  boundary = nil
  while true
    boundary = "------payments#{os.time!}#{math.random 100000000, 999999999}"
    collides = false
    for part in *parts
      if part.content\find boundary, 1, true
        collides = true
        break

    break unless collides

  buffer = {}
  for part in *parts
    disposition = "form-data; name=\"#{part.name}\""
    if part.filename
      disposition ..= "; filename=\"#{part.filename}\""

    table.insert buffer, "--#{boundary}\r\n"
    table.insert buffer, "Content-Disposition: #{disposition}\r\n"
    table.insert buffer, "Content-Type: #{part.content_type or "application/octet-stream"}\r\n\r\n"
    table.insert buffer, part.content
    table.insert buffer, "\r\n"

  table.insert buffer, "--#{boundary}--\r\n"
  concat(buffer), "multipart/form-data; boundary=#{boundary}"

-- Paypal REST API:
-- https://developer.paypal.com/docs/api/
class PayPalRest extends require "payments.base_client"
  api_version: "v1"

  @urls: {
    default: "https://api.paypal.com/" -- + api_version
    sandbox: "https://api.sandbox.paypal.com/" -- + api_version

    login_default: "https://www.paypal.com/signin/authorize"
    login_sandbox: "https://www.sandbox.paypal.com/signin/authorize"
  }

  new: (opts={}) =>
    @sandbox = opts.sandbox or false
    @url = @sandbox and @@urls.sandbox or @@urls.default
    @client_id = assert opts.client_id, "missing client id"
    @secret = assert opts.secret, "missing secret"
    @bn_code = opts.bn_code

    if opts.api_version
      @api_version = opts.api_version

    @partner_id = opts.partner_id

    super opts

  url_with_version: (v=@api_version)=>
    "#{@url}#{v}/"

  format_price: (...) => format_price ...

  log_in_url: (opts={}) =>
    url = if @sandbox
      @@urls.login_sandbox
    else
      @@urls.login_default

    params = encode_query_string {
      client_id: assert @client_id, "missing client id"
      response_type: opts.response_type or "code"
      scope: opts.scope or "openid"
      redirect_uri: assert opts.redirect_uri, "missing redirect uri"
      nonce: opts.nonce
      state: opts.state
    }

    "#{url}?#{params}"

  identity_token: (opts={}) =>
    parse_url = require("socket.url").parse
    url = "#{@url_with_version "v1"}identity/openidconnect/tokenservice"
    host = assert parse_url(url).host

    body = if opts.refresh_token
      encode_query_string {
        grant_type: "refresh_token"
        refresh_token: opts.refresh_token
      }
    elseif opts.code
      encode_query_string {
        grant_type: "authorization_code"
        code: opts.code
      }
    else
      error "unknown method for identity token (expecting code or refresh_token)"

    import encode_base64 from require "lapis.util.encoding"

    headers = {
      "Host": host
      "Content-length":tostring(#body)
      "Authorization": "Basic #{encode_base64 "#{@client_id}:#{@secret}"}"
      "Content-Type": "application/x-www-form-urlencoded"
      "Accept": "application/json"
      "Accept-Language": "en_US"
    }

    out = {}

    res, status = assert @http!.request {
      method: "POST"
      :url
      :headers

      sink: ltn12.sink.table out
      source: body and ltn12.source.string(body) or nil

      protocol: @http_provider == "ssl.https" and "sslv23" or nil
    }

    out = table.concat out, ""

    if out\match "^{"
      out = json.decode out

    unless status == 200
      return nil, out

    out

  identity_userinfo: (opts={}) =>
    assert opts.access_token, "missing access token"

    res, status = @_request {
      method: "GET"
      path: "oauth2/token/userinfo"
      url_params: {
        schema: "openid"
      }
      access_token: opts.access_token
    }

    unless status == 200
      return nil, res

    res

  need_refresh: =>
    return true unless @last_token
    -- give it a 100 second buffer since who the h*ck knows what time paypal
    -- generated the expires for
    os.time! > @last_token_time + @last_token.expires_in - 100

  refresh_token: =>
    return unless @need_refresh!

    import encode_base64 from require "lapis.util.encoding"

    out = {}

    body = encode_query_string grant_type: "client_credentials"

    parse_url = require("socket.url").parse
    url = "#{@url_with_version "v1"}oauth2/token"

    host = assert parse_url(url).host

    res, status = assert @http!.request {
      :url
      method: "POST"
      sink: ltn12.sink.table out
      source: ltn12.source.string(body)
      headers: {
        "Host": host
        "Content-length": tostring #body
        "Authorization": "Basic #{encode_base64 "#{@client_id}:#{@secret}"}"
        "Content-Type": "application/x-www-form-urlencoded"
        "Accept": "application/json"
        "Accept-Language": "en_US"
      }

      protocol: @http_provider == "ssl.https" and "sslv23" or nil
    }

    @last_token_time = os.time!
    @last_token = json.decode concat out
    @access_token = @last_token.access_token
    assert @access_token, "failed to get token from refresh (#{status})"

    true

  _request: (opts={}) =>
    assert opts.method, "missing method"
    assert opts.path, "missing path"

    {:method, :path, :params, :url_params} = opts

    authorization = if opts.access_token
      "Bearer #{opts.access_token}"
    else
      @refresh_token!
      "Bearer #{@access_token}"

    out = {}

    body, content_type = if opts.multipart
      encode_multipart opts.multipart
    elseif params
      json.encode(params), "application/json"

    url = "#{@url_with_version opts.api_version}#{path}"

    if url_params
      url ..= "?" .. encode_query_string url_params

    parse_url = require("socket.url").parse
    host = assert parse_url(@url_with_version!).host

    headers = extend {
      "Host": host
      "Content-length": body and tostring(#body) or nil
      "Authorization": authorization
      "Content-Type": content_type
      "Accept": "application/json"
      "Accept-Language": "en_US"
    }, opts.headers

    res, status = assert @http!.request {
      :url
      :method
      :headers

      sink: ltn12.sink.table out
      source: body and ltn12.source.string(body) or nil

      protocol: @http_provider == "ssl.https" and "sslv23" or nil
    }

    out = concat out
    json.decode(out), status

  get_payments: (opts) =>
    @_request {
      method: "GET"
      path: "payments/payment"
      params: opts
    }

  payout: (opts) =>
    email = assert opts.email, "missing email"
    amount = assert opts.amount, "missing amount"
    currency = assert opts.currency, "missing currency"

    assert type(amount) == "string", "amount should be formatted as string (0.00)"

    note = opts.note or "Payout"
    email_subject = opts.email_subject or "You got a payout"


    @_request {
      method: "POST"
      path: "payments/payouts"
      url_params: {
        sync_mode: "true"
      }
      params: {
        sender_batch_header: {
          :email_subject
        }
        items: {
          {
            recipient_type: "EMAIL"
            amount: {
              value: amount
              :currency
            }
            receiver: email
            :note
          }
        }
      }
    }

  get_payout: (batch_id) =>
    -- GET /v1/payments/payouts/<payout_batch_id>
    @_request {
      method: "GET"
      path: "payments/payouts/#{batch_id}"
    }

  get_balance: (params) =>
    -- GET /v1/reporting/balances
    @_request {
      method: "GET"
      path: "reporting/balances"
      url_params: params
    }

  get_transaction_report: (params) =>
    -- GET /v1/reporting/transactions
    @_request {
      method: "GET"
      path: "reporting/transactions"
      url_params: params
    }

  get_sale_transaction: (transaction_id, opts) =>
    -- GET /v1/payments/sale/<Transaction-Id>
    @_request {
      method: "GET"
      path: "payments/sale/#{transaction_id}"
      api_version: opts and opts.api_version
    }

  -- deprecated method alias
  sale_transaction: (...) => @get_sale_transaction ...

  create_payment: (opts) =>
    @_request {
      method: "POST"
      path: "payments/payment"
      params: opts
    }

  execute_payment: (payment_id, opts) =>
    @_request {
      method: "POST"
      path: "payments/payment/#{payment_id}/execute"
      params: opts
    }

  refund_sale: (sale_id, opts={}) =>
    @_request {
      method: "POST"
      path: "payments/sale/#{sale_id}/refund"
      params: opts
    }

  get_payment: (payment_id) =>
    -- GET /v1/payments/payment/<Payment-Id>
    @_request {
      method: "GET"
      path: "payments/payment/#{payment_id}"
    }

  get_customer_partner_referral: (partner_referral_id, opts) =>
    assert partner_referral_id, "missing partner referral id"
    @_request {
      method: "GET"
      path: "customer/partner-referrals/#{partner_referral_id}"
      url_params: opts
    }

  get_customer_partner_merchant_integration: (partner_id, merchant_id, opts) =>
    assert partner_id, "missing partner id"
    assert merchant_id, "missing merchant id"

    -- /v1/customer/partners/{partner_id}/merchant-integrations/{merchant_id}
    @_request {
      method: "GET"
      path: "customer/partners/#{partner_id}/merchant-integrations/#{merchant_id}"
      url_params: opts
    }

  -- POST /v1/customer/partner-referrals
  create_customer_partner_referral: (opts) =>
    @_request {
      method: "POST"
      path: "customer/partner-referrals"
      params: opts
    }

  get_customer_disputes: (opts) =>
    @_request {
      method: "GET"
      path: "customer/disputes"
      url_params: opts
    }

  get_customer_dispute: (dispute_id, opts) =>
    assert dispute_id, "missing dispute id"
    @_request {
      method: "GET"
      path: "customer/disputes/#{dispute_id}"
      api_version: opts and opts.api_version
      headers: opts and opts.headers
    }

  -- https://developer.paypal.com/api/customer-disputes/v1/#disputes-actions_accept-claim
  dispute_accept_claim: (dispute_id, opts) =>
    assert dispute_id, "missing dispute id"
    @_request {
      method: "POST"
      api_version: "v1"
      path: "customer/disputes/#{dispute_id}/accept-claim"
      params: opts or {}
    }

  dispute_escalate: (dispute_id, opts) =>
    assert dispute_id, "missing dispute id"
    @_request {
      method: "POST"
      api_version: "v1"
      path: "customer/disputes/#{dispute_id}/escalate"
      params: opts or {}
    }

  -- https://developer.paypal.com/api/customer-disputes/v1/#disputes-actions_send-message
  dispute_send_message: (dispute_id, opts) =>
    assert dispute_id, "missing dispute id"
    @_request {
      method: "POST"
      api_version: "v1"
      path: "customer/disputes/#{dispute_id}/send-message"
      params: opts or {}
    }

  -- https://developer.paypal.com/api/customer-disputes/v1/#disputes-actions_provide-evidence
  -- evidences: array of evidence objects, eg. {evidence_type: "PROOF_OF_FULFILLMENT", notes: "..."}
  -- opts.files: array of {filename:, content:, content_type:}
  -- opts.headers: extra request headers, eg. PayPal-Auth-Assertion
  dispute_provide_evidence: (dispute_id, evidences, opts) =>
    assert dispute_id, "missing dispute id"
    assert type(evidences) == "table" and next(evidences), "missing evidences"

    parts = {
      {
        name: "input"
        filename: "input.json"
        content_type: "application/json"
        content: json.encode { :evidences }
      }
    }

    if opts and opts.files
      for file in *opts.files
        table.insert parts, {
          name: file.name or "evidence-file"
          filename: assert file.filename, "file missing filename"
          content_type: file.content_type
          content: assert file.content, "file missing content"
        }

    @_request {
      method: "POST"
      api_version: "v1"
      path: "customer/disputes/#{dispute_id}/provide-evidence"
      multipart: parts
      headers: opts and opts.headers
    }

  create_checkout_order: (params, opts) =>
    @_request {
      method: "POST"
      path: "checkout/orders"
      params: params
      api_version: opts and opts.api_version
      headers: extend {
        "PayPal-Partner-Attribution-Id": @bn_code
      }, opts and opts.headers
    }
  
  get_order: (order_id, opts) =>
    assert order_id, "missing order id"
    @_request {
      method: "GET"
      path: "checkout/orders/#{order_id}"
      api_version: opts and opts.api_version
    }

  capture_order: (order_id, opts) =>
    assert order_id, "missing order id"

    @_request {
      method: "POST"
      path: "checkout/orders/#{order_id}/capture"
      params: {}
      api_version: opts and opts.api_version
      headers: extend {
        "PayPal-Partner-Attribution-Id": @bn_code
      }, opts and opts.headers
    }

  get_capture: (capture_id, opts) =>
    assert capture_id, "missing capture id"
    @_request {
      method: "GET"
      path: "payments/captures/#{capture_id}"
      api_version: opts and opts.api_version
    }

  refund_capture: (capture_id, opts) =>
    assert capture_id, "missing capture id"
    @_request {
      method: "POST"
      path: "payments/captures/#{capture_id}/refund"
      params: {}
      api_version: opts and opts.api_version
      headers: opts and opts.headers
    }
