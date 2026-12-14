local ltn12 = require("ltn12")
local json = require("cjson.safe")
local encode_query_string, parse_query_string
do
  local _obj_0 = require("lapis.util")
  encode_query_string, parse_query_string = _obj_0.encode_query_string, _obj_0.parse_query_string
end
local encode_base64, hmac_sha256
do
  local _obj_0 = require("lapis.util.encoding")
  encode_base64, hmac_sha256 = _obj_0.encode_base64, _obj_0.hmac_sha256
end
local request_headers
request_headers = function(request_opts)
  if request_opts and request_opts.idempotency_key then
    return {
      ["Idempotency-Key"] = request_opts.idempotency_key
    }
  end
end
local to_hex
to_hex = function(str)
  return (str:gsub(".", function(c)
    return string.format("%02x", c:byte())
  end))
end
local constant_time_equals
constant_time_equals = function(a, b)
  if not (#a == #b) then
    return false
  end
  local diff = 0
  for i = 1, #a do
    diff = diff + (a:byte(i) == b:byte(i) and 0 or 1)
  end
  return diff == 0
end
local Stripe
do
  local _class_0
  local _parent_0 = require("payments.base_client")
  local resource
  local _base_0 = {
    api_url = "https://api.stripe.com/v1/",
    for_account_id = function(self, account_id)
      local out = Stripe({
        client_id = self.client_id,
        client_secret = self.client_secret,
        publishable_key = self.publishable_key,
        stripe_account_id = account_id,
        stripe_version = self.stripe_version,
        http_provider = self.http_provider
      })
      out.http = self.http
      return out
    end,
    calculate_fee = function(self, currency, transactions_count, amount, medium)
      local _exp_0 = medium
      if "default" == _exp_0 then
        return transactions_count * 30 + math.floor(amount * 0.029)
      elseif "bitcoin" == _exp_0 then
        return math.floor(amount * 0.005)
      else
        return error("don't know how to calculate stripe fee for medium " .. tostring(medium))
      end
    end,
    connect_url = function(self, opts)
      return "https://connect.stripe.com/oauth/authorize?" .. encode_query_string({
        response_type = "code",
        scope = "read_write",
        client_id = self.client_id,
        state = opts and opts.state
      })
    end,
    oauth_token = function(self, code)
      local out = { }
      local parse_url = require("socket.url").parse
      local body = encode_query_string({
        code = code,
        client_secret = self.client_secret,
        grant_type = "authorization_code"
      })
      local connect_url = "https://connect.stripe.com/oauth/token"
      local success, status = self:http().request({
        url = connect_url,
        method = "POST",
        sink = ltn12.sink.table(out),
        headers = {
          ["Host"] = assert(parse_url(connect_url).host, "failed to get host"),
          ["Content-Type"] = "application/x-www-form-urlencoded",
          ["Content-length"] = body and tostring(#body) or nil
        },
        source = ltn12.source.string(body),
        protocol = self.http_provider == "ssl.https" and "sslv23" or nil
      })
      if not (success) then
        return nil, "http request failed: " .. tostring(status)
      end
      out = table.concat(out)
      if not (status == 200) then
        return nil, "got status " .. tostring(status) .. ": " .. tostring(out)
      end
      return self:_decode_response(out, status)
    end,
    deauthorize = function(self, stripe_user_id)
      local out = { }
      local parse_url = require("socket.url").parse
      local body = encode_query_string({
        client_id = self.client_id,
        stripe_user_id = assert(stripe_user_id, "missing stripe_user_id")
      })
      local connect_url = "https://connect.stripe.com/oauth/deauthorize"
      local success, status = self:http().request({
        url = connect_url,
        method = "POST",
        sink = ltn12.sink.table(out),
        headers = {
          ["Host"] = assert(parse_url(connect_url).host, "failed to get host"),
          ["Authorization"] = "Basic " .. encode_base64(self.client_secret .. ":"),
          ["Content-Type"] = "application/x-www-form-urlencoded",
          ["Content-length"] = tostring(#body)
        },
        source = ltn12.source.string(body),
        protocol = self.http_provider == "ssl.https" and "sslv23" or nil
      })
      if not (success) then
        return nil, "http request failed: " .. tostring(status)
      end
      local res, err = self:_decode_response(table.concat(out), status)
      if not (res) then
        return nil, err
      end
      if res.error then
        return nil, res.error_description or res.error, res, status
      end
      return res, status
    end,
    _request = function(self, method, path, params, access_token, more_headers)
      if access_token == nil then
        access_token = self.client_secret
      end
      local out = { }
      if params then
        do
          local _tbl_0 = { }
          for k, v in pairs(params) do
            _tbl_0[k] = tostring(v)
          end
          params = _tbl_0
        end
      end
      local body
      if method ~= "GET" then
        body = params and encode_query_string(params)
      end
      local parse_url = require("socket.url").parse
      local headers = {
        ["Host"] = assert(parse_url(self.api_url).host, "failed to get host"),
        ["Authorization"] = "Basic " .. encode_base64(access_token .. ":"),
        ["Content-Type"] = "application/x-www-form-urlencoded",
        ["Content-length"] = body and tostring(#body) or nil,
        ["Stripe-Account"] = self.stripe_account_id,
        ["Stripe-Version"] = self.stripe_version
      }
      if more_headers then
        for k, v in pairs(more_headers) do
          headers[k] = v
        end
      end
      local url = self.api_url .. path
      if method == "GET" and params then
        url = url .. "?" .. tostring(encode_query_string(params))
      end
      local success, status = self:http().request({
        url = url,
        method = method,
        headers = headers,
        sink = ltn12.sink.table(out),
        source = body and ltn12.source.string(body) or nil,
        protocol = self.http_provider == "ssl.https" and "sslv23" or nil
      })
      if not (success) then
        return nil, "http request failed: " .. tostring(status)
      end
      local res, err = self:_decode_response(table.concat(out), status)
      if not (res) then
        return nil, err
      end
      return self:_format_response(res, status)
    end,
    _decode_response = function(self, body, status)
      local res = json.decode(body)
      if not (type(res) == "table") then
        return nil, "invalid response (status " .. tostring(status) .. "): " .. tostring(body:sub(1, 200))
      end
      return res
    end,
    _format_response = function(self, res, status)
      if res.error then
        return nil, res.error.message, res, status
      else
        return res, status
      end
    end,
    _iterate_resource = function(self, method, opts)
      local last_id = opts and opts.starting_after
      return coroutine.wrap(function()
        while true do
          local iteration_opts = {
            limit = 50,
            starting_after = last_id
          }
          if opts then
            for k, v in pairs(opts) do
              local _continue_0 = false
              repeat
                if k == "starting_after" then
                  _continue_0 = true
                  break
                end
                iteration_opts[k] = v
                _continue_0 = true
              until true
              if not _continue_0 then
                break
              end
            end
          end
          local items = assert(method(self, iteration_opts))
          local _list_0 = items.data
          for _index_0 = 1, #_list_0 do
            local a = _list_0[_index_0]
            last_id = a.id
            coroutine.yield(a)
          end
          if not (items.has_more) then
            break
          end
          if not (last_id) then
            break
          end
        end
      end)
    end,
    charge = function(self, opts)
      local access_token, card, customer, source, amount, currency, description, fee
      access_token, card, customer, source, amount, currency, description, fee = opts.access_token, opts.card, opts.customer, opts.source, opts.amount, opts.currency, opts.description, opts.fee
      assert(tonumber(amount), "missing amount")
      local application_fee
      if fee and fee > 0 then
        application_fee = fee
      end
      return self:_request("POST", "charges", {
        card = card,
        customer = customer,
        source = source,
        amount = amount,
        description = description,
        currency = currency,
        application_fee = application_fee
      }, access_token)
    end,
    create_card = function(self, customer_id, opts)
      return self:_request("POST", "customers/" .. tostring(customer_id) .. "/sources", opts)
    end,
    update_card = function(self, customer_id, card_id, opts)
      return self:_request("POST", "customers/" .. tostring(customer_id) .. "/sources/" .. tostring(card_id), opts)
    end,
    get_card = function(self, customer_id, card_id, opts)
      return self:_request("GET", "customers/" .. tostring(customer_id) .. "/sources/" .. tostring(card_id), opts)
    end,
    delete_customer_card = function(self, customer_id, card_id, opts)
      return self:_request("DELETE", "customers/" .. tostring(customer_id) .. "/sources/" .. tostring(card_id), opts)
    end,
    get_token = function(self, token_id)
      return self:_request("GET", "tokens/" .. tostring(token_id))
    end,
    refund_charge = function(self, charge_id, refund_params, request_opts)
      local params = {
        charge = charge_id
      }
      if refund_params then
        for k, v in pairs(refund_params) do
          params[k] = v
        end
      end
      return self:_request("POST", "refunds", params, nil, request_headers(request_opts))
    end,
    refund_payment_intent = function(self, payment_intent_id, refund_params, request_opts)
      local params = {
        payment_intent = payment_intent_id
      }
      if refund_params then
        for k, v in pairs(refund_params) do
          params[k] = v
        end
      end
      return self:_request("POST", "refunds", params, nil, request_headers(request_opts))
    end,
    mark_fraud = function(self, charge_id)
      return self:_request("POST", "charges/" .. tostring(charge_id), {
        ["fraud_details[user_report]"] = "fraudulent"
      })
    end,
    transfer = function(self, destination, currency, amount, request_opts)
      assert("USD" == currency, "usd only for now")
      assert(tonumber(amount), "invalid amount")
      return self:_request("POST", "transfers", {
        destination = destination,
        currency = currency,
        amount = amount
      }, nil, request_headers(request_opts))
    end,
    fill_test_balance = function(self, amount)
      if amount == nil then
        amount = 50000
      end
      assert(self.client_secret:match("^sk_test_"), "can only fill account in test")
      return self:_request("POST", "charges", {
        amount = amount,
        currency = "USD",
        ["source[object]"] = "card",
        ["source[number]"] = "4000000000000077",
        ["source[exp_month]"] = "2",
        ["source[exp_year]"] = "22"
      })
    end,
    get_balance = function(self)
      return self:_request("GET", "balance")
    end,
    create_checkout_session = function(self, opts)
      return self:_request("POST", "checkout/sessions", opts)
    end,
    get_checkout_session = function(self, session_id, opts)
      return self:_request("GET", "checkout/sessions/" .. tostring(session_id), opts)
    end,
    list_payment_intents = function(self, opts, ...)
      return self:_request("GET", "payment_intents", opts, ...)
    end,
    get_payment_intent = function(self, payment_intent_id, opts, ...)
      return self:_request("GET", "payment_intents/" .. tostring(payment_intent_id), opts, ...)
    end,
    create_payment_intent = function(self, opts, ...)
      return self:_request("POST", "payment_intents", opts, ...)
    end,
    update_payment_intent = function(self, payment_intent_id, opts, ...)
      return self:_request("POST", "payment_intents/" .. tostring(payment_intent_id), opts, ...)
    end,
    confirm_payment_intent = function(self, payment_intent_id, opts, ...)
      return self:_request("POST", "payment_intents/" .. tostring(payment_intent_id) .. "/confirm", opts, ...)
    end,
    capture_payment_intent = function(self, payment_intent_id, opts, ...)
      return self:_request("POST", "payment_intents/" .. tostring(payment_intent_id) .. "/capture", opts, ...)
    end,
    cancel_payment_intent = function(self, payment_intent_id, opts, ...)
      return self:_request("POST", "payment_intents/" .. tostring(payment_intent_id) .. "/cancel", opts, ...)
    end,
    list_setup_intents = function(self, opts, ...)
      return self:_request("GET", "setup_intents", opts, ...)
    end,
    get_setup_intent = function(self, setup_intent_id, opts, ...)
      return self:_request("GET", "setup_intents/" .. tostring(setup_intent_id), opts, ...)
    end,
    create_setup_intent = function(self, opts, ...)
      return self:_request("POST", "setup_intents", opts, ...)
    end,
    update_setup_intent = function(self, setup_intent_id, opts, ...)
      return self:_request("POST", "setup_intents/" .. tostring(setup_intent_id), opts, ...)
    end,
    confirm_setup_intent = function(self, setup_intent_id, opts, ...)
      return self:_request("POST", "setup_intents/" .. tostring(setup_intent_id) .. "/confirm", opts, ...)
    end,
    cancel_setup_intent = function(self, setup_intent_id, opts, ...)
      return self:_request("POST", "setup_intents/" .. tostring(setup_intent_id) .. "/cancel", opts, ...)
    end,
    get_payment_method = function(self, payment_method_id, opts, ...)
      return self:_request("GET", "payment_methods/" .. tostring(payment_method_id), opts, ...)
    end,
    update_payment_method = function(self, payment_method_id, opts, ...)
      return self:_request("POST", "payment_methods/" .. tostring(payment_method_id), opts, ...)
    end,
    list_customer_payment_methods = function(self, customer_id, opts, ...)
      return self:_request("GET", "customers/" .. tostring(customer_id) .. "/payment_methods", opts, ...)
    end,
    attach_payment_method = function(self, payment_method_id, customer_id, ...)
      return self:_request("POST", "payment_methods/" .. tostring(payment_method_id) .. "/attach", {
        customer = customer_id
      }, ...)
    end,
    detach_payment_method = function(self, payment_method_id, ...)
      return self:_request("POST", "payment_methods/" .. tostring(payment_method_id) .. "/detach", nil, ...)
    end,
    get_confirmation_token = function(self, confirmation_token_id, opts, ...)
      return self:_request("GET", "confirmation_tokens/" .. tostring(confirmation_token_id), opts, ...)
    end,
    search_charges = function(self, query, opts, ...)
      local params = {
        query = assert(query, "missing query")
      }
      if opts then
        for k, v in pairs(opts) do
          params[k] = v
        end
      end
      return self:_request("GET", "charges/search", params, ...)
    end,
    search = function(self, ...)
      return self:_request("GET", "search", ...)
    end
  }
  _base_0.__index = _base_0
  setmetatable(_base_0, _parent_0.__base)
  _class_0 = setmetatable({
    __init = function(self, opts)
      self.client_id = assert(opts.client_id, "missing client id")
      self.client_secret = assert(opts.client_secret, "missing client secret")
      self.publishable_key = opts.publishable_key
      self.stripe_account_id = opts.stripe_account_id
      self.stripe_version = opts.stripe_version
      return _class_0.__parent.__init(self, opts)
    end,
    __base = _base_0,
    __name = "Stripe",
    __parent = _parent_0
  }, {
    __index = function(cls, name)
      local val = rawget(_base_0, name)
      if val == nil then
        local parent = rawget(cls, "__parent")
        if parent then
          return parent[name]
        end
      else
        return val
      end
    end,
    __call = function(cls, ...)
      local _self_0 = setmetatable({}, _base_0)
      cls.__init(_self_0, ...)
      return _self_0
    end
  })
  _base_0.__class = _class_0
  local self = _class_0
  self.verify_webhook_signature = function(self, body, signature_header, secret, tolerance)
    if tolerance == nil then
      tolerance = 300
    end
    assert(secret, "missing webhook secret")
    if not (type(signature_header) == "string") then
      return nil, "missing"
    end
    local timestamp
    local signatures = { }
    for part in signature_header:gmatch("[^,]+") do
      local key, value = part:match("^%s*([^=]+)=(.-)%s*$")
      local _exp_0 = key
      if "t" == _exp_0 then
        timestamp = value
      elseif "v1" == _exp_0 then
        table.insert(signatures, value)
      end
    end
    if not (timestamp and next(signatures)) then
      return nil, "malformed"
    end
    local expected = to_hex(hmac_sha256(secret, tostring(timestamp) .. "." .. tostring(body)))
    local matched = false
    for _index_0 = 1, #signatures do
      local signature = signatures[_index_0]
      if constant_time_equals(signature, expected) then
        matched = true
      end
    end
    if not (matched) then
      return nil, "mismatch"
    end
    timestamp = tonumber(timestamp)
    if not (timestamp and math.abs(os.time() - timestamp) <= tolerance) then
      return nil, "stale"
    end
    return true
  end
  resource = function(name, resource_opts)
    if resource_opts == nil then
      resource_opts = { }
    end
    local singular = resource_opts.singular or name:gsub("s$", "")
    local api_path = resource_opts.path or name
    local list_method = "list_" .. tostring(name)
    if not (resource_opts.get == false) then
      local _update_0 = list_method
      self.__base[_update_0] = self.__base[_update_0] or function(self, ...)
        return self:_request("GET", api_path, ...)
      end
      local _update_1 = "each_" .. tostring(singular)
      self.__base[_update_1] = self.__base[_update_1] or function(self, ...)
        return self:_iterate_resource(self[list_method], ...)
      end
      local _update_2 = "get_" .. tostring(singular)
      self.__base[_update_2] = self.__base[_update_2] or function(self, id, ...)
        return self:_request("GET", tostring(api_path) .. "/" .. tostring(id), ...)
      end
    end
    if not (resource_opts.edit == false) then
      local _update_0 = "update_" .. tostring(singular)
      self.__base[_update_0] = self.__base[_update_0] or function(self, id, opts, ...)
        if resource_opts.update then
          opts = resource_opts.update(self, opts)
        end
        return self:_request("POST", tostring(api_path) .. "/" .. tostring(id), opts, ...)
      end
      local _update_1 = "delete_" .. tostring(singular)
      self.__base[_update_1] = self.__base[_update_1] or function(self, id)
        return self:_request("DELETE", tostring(api_path) .. "/" .. tostring(id))
      end
      local _update_2 = "create_" .. tostring(singular)
      self.__base[_update_2] = self.__base[_update_2] or function(self, opts, ...)
        if resource_opts.create then
          opts = resource_opts.create(self, opts)
        end
        return self:_request("POST", api_path, opts, ...)
      end
    end
  end
  resource("accounts", {
    create = function(self, opts)
      if opts.managed == nil then
        opts.managed = true
      end
      assert(opts.country, "missing country")
      assert(opts.email, "missing country")
      return opts
    end
  })
  resource("customers")
  resource("charges")
  resource("disputes", {
    edit = false
  })
  resource("refunds", {
    edit = false
  })
  resource("transfers", {
    edit = false
  })
  resource("balance_transactions", {
    edit = false,
    path = "balance/history"
  })
  resource("application_fees", {
    edit = false
  })
  resource("events", {
    edit = false
  })
  resource("bitcoin_receivers", {
    edit = false,
    path = "bitcoin/receivers"
  })
  resource("products")
  resource("plans")
  resource("subscriptions")
  resource("invoices", {
    edit = false
  })
  resource("upcoming_invoices", {
    edit = false,
    path = "invoices/upcoming"
  })
  resource("coupons")
  if _parent_0.__inherited then
    _parent_0.__inherited(_parent_0, _class_0)
  end
  Stripe = _class_0
end
return {
  Stripe = Stripe
}
