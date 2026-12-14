import types from require "tableshape"
import make_http, assert_shape, url_shape, query_string_shape from require "spec.helpers"

import parse_query_string, to_json from require "lapis.util"

describe "stripe", ->
  it "creates a stripe object", ->
    import Stripe from require "payments.stripe"
    stripe = assert Stripe {
      client_id: "client_id"
      client_secret: "client_secret"
      publishable_key: "publishable_key"
    }

  describe "verify_webhook_signature", ->
    import Stripe from require "payments.stripe"

    secret = "whsec_test"
    body = '{"id": "evt_one"}'

    sign = (timestamp, signing_secret=secret) ->
      import hmac_sha256 from require "lapis.util.encoding"
      digest = hmac_sha256 signing_secret, "#{timestamp}.#{body}"
      (digest\gsub ".", (c) -> string.format "%02x", c\byte!)

    it "accepts valid signature", ->
      t = os.time!
      assert.same {true}, {
        Stripe\verify_webhook_signature body, "t=#{t},v1=#{sign t}", secret
      }

    it "accepts any matching v1 when secrets are rolled", ->
      t = os.time!
      header = "t=#{t},v1=#{sign t, "whsec_old"},v1=#{sign t},v0=abc"
      assert.same {true}, {
        Stripe\verify_webhook_signature body, header, secret
      }

    it "rejects missing header", ->
      assert.same {nil, "missing"}, {
        Stripe\verify_webhook_signature body, nil, secret
      }

    it "rejects malformed header", ->
      assert.same {nil, "malformed"}, {
        Stripe\verify_webhook_signature body, "t=#{os.time!}", secret
      }

      assert.same {nil, "malformed"}, {
        Stripe\verify_webhook_signature body, "v1=#{sign os.time!}", secret
      }

    it "rejects wrong secret", ->
      t = os.time!
      assert.same {nil, "mismatch"}, {
        Stripe\verify_webhook_signature body, "t=#{t},v1=#{sign t, "whsec_other"}", secret
      }

    it "rejects modified body", ->
      t = os.time!
      assert.same {nil, "mismatch"}, {
        Stripe\verify_webhook_signature body .. " ", "t=#{t},v1=#{sign t}", secret
      }

    it "rejects stale timestamp", ->
      t = os.time! - 1000
      assert.same {nil, "stale"}, {
        Stripe\verify_webhook_signature body, "t=#{t},v1=#{sign t}", secret
      }

      assert.same {true}, {
        Stripe\verify_webhook_signature body, "t=#{t},v1=#{sign t}", secret, 2000
      }

  describe "with client", ->
    local stripe, http_requests, http_fn
    local api_response

    -- create a test case where whatver is called in fn creates a single http
    -- request that matches what is described in opts
    api_request = (opts={}, fn) ->
      method = opts.method or "GET"
      spec_name = opts.name or "#{method} #{opts.path}"

      it spec_name, ->
        response = { fn! }

        assert.same {
          opts.response_object or {hello: "world"}
          200
        }, response

        req = assert http_requests[#http_requests], "expected http request"

        headers = {
          "Host": "api.stripe.com"
          "Content-Type": "application/x-www-form-urlencoded"
          "Content-length": opts.body and types.pattern "%d+"
          "Authorization": "Basic Y2xpZW50X3NlY3JldDo="
        }

        if opts.headers
          for k,v in pairs opts.headers
            headers[k] = v

        assert_shape req, types.shape {
          :method
          url: "https://api.stripe.com/v1#{assert opts.path, "missing path"}"

          sink: types.function
          source: opts.body and types.function

          headers: types.shape headers
        }

        if opts.body
          source = req.source!
          source_data = parse_query_string source
          expected = {k,v for k,v in pairs source_data when type(k) == "string"}
          assert.same opts.body, expected

    before_each ->
      api_response = nil -- reset to default
      import Stripe from require "payments.stripe"
      http_fn, http_requests = make_http (req) ->
        ltn12 = require "ltn12"

        -- if api_response is a function then it call it once per http request
        -- using pump.step. Use a coroutine.wrap to output multiple responses
        switch type(api_response)
          when "function"
            ltn12.pump.step api_response, req.sink
          else
            req.sink api_response or '{"hello": "world"}'

      stripe = assert Stripe {
        client_id: "client_id"
        client_secret: "client_secret"
      }
      stripe.http = http_fn

    describe "with account", ->
      api_request {
        path: "/charges/hello_world"
        headers: {
          "Stripe-Account": "acct_one"
        }
      }, ->
        stripe\for_account_id("acct_one")\get_charge "hello_world"

    describe "disputes", ->
      api_request {
        path: "/disputes?limit=20"
      }, ->
        stripe\list_disputes {
          limit: 20
        }

    describe "charges", ->
      api_request {
        path: "/accounts"
      }, ->
        stripe\list_accounts!

      api_request {
        path: "/charges/cr_cool"
      }, ->
        stripe\get_charge "cr_cool"

      -- creates basic charge
      api_request {
        method: "POST"
        path: "/charges"
        body: {
          card: "x_card"
          amount: "500"
          currency: "USD"
          application_fee: "200"
          description: "test charge"
          "metadata[purchase_id]": "hello world"
        }
      }, ->
        stripe\create_charge {
          card: "x_card"
          amount: 500
          currency: "USD"
          application_fee: 200
          description: "test charge"
          "metadata[purchase_id]": "hello world"
        }

      -- creates charge with custom access token
      api_request {
        method: "POST"
        path: "/charges"
        headers: {
          Authorization: "Basic eF9zZWxsZXJfdG9rOg=="
        }
        body: {
          card: "x_card"
          amount: "500"
          currency: "USD"
          application_fee: "200"
          description: "test charge"
        }
      }, ->
        stripe\create_charge {
          card: "x_card"
          amount: 500
          currency: "USD"
          application_fee: 200
          description: "test charge"
        }, "x_seller_tok"

      -- creates charge with deprecated charge method
      -- note: application_fee is passed as fee
      -- note: access_token can be passed in to the opts, instead of argument
      api_request {
        method: "POST"
        path: "/charges"
        headers: {
          Authorization: "Basic eF9zZWxsZXJfdG9rOg=="
        }
        body: {
          card: "x_card"
          amount: "500"
          currency: "USD"
          application_fee: "200"
          description: "test charge"
        }
      }, ->
        stripe\charge {
          access_token: "x_seller_tok"
          card: "x_card"
          amount: 500
          currency: "USD"
          fee: 200
          description: "test charge"
        }

      describe "each_charge", ->
        it "iterates through empty result", ->
          api_response = coroutine.wrap ->
            coroutine.yield to_json {
              has_more: false
              data: {}
            }

          count = 0
          for charge in stripe\each_charge!
            count += 1

          assert.same 0, count

          assert_shape http_requests, types.shape {
            types.partial {
              method: "GET"
              url: url_shape {
                scheme: "https"
                query: query_string_shape {
                  limit: "50"
                }
              }
            }
          }

        it "iterates through result with one page with initial params", ->
          api_response = coroutine.wrap ->
            coroutine.yield to_json {
              has_more: false
              data: {
                { id: "ch_one" }
                { id: "ch_two" }
              }
            }

          results = [charge for charge in stripe\each_charge limit: 5]

          assert.same {
            { id: "ch_one" }
            { id: "ch_two" }
          }, results

          assert_shape http_requests, types.shape {
            types.partial {
              method: "GET"
              url: url_shape {
                scheme: "https"
                query: query_string_shape {
                  limit: "5"
                }
              }
            }
          }

        it "iterates through multiple pages", ->
          api_response = coroutine.wrap ->
            coroutine.yield to_json {
              has_more: true
              data: {
                { id: "ch_one" }
                { id: "ch_two" }
              }
            }

            coroutine.yield to_json {
              has_more: false
              data: {
                { id: "ch_three" }
                { id: "ch_four" }
              }
            }

          results = [charge for charge in stripe\each_charge limit: 100]
          assert.same {
            { id: "ch_one" }
            { id: "ch_two" }
            { id: "ch_three" }
            { id: "ch_four" }
          }, results

          assert_shape http_requests, types.shape {
            types.partial {
              method: "GET"
              url: url_shape {
                scheme: "https"
                query: query_string_shape {
                  limit: "100"
                }
              }
            }

            types.partial {
              method: "GET"
              url: url_shape {
                scheme: "https"
                query: query_string_shape {
                  limit: "100"
                  starting_after: "ch_two"
                }
              }
            }

          }

        it "iterates through multiple pages with initial starting_after", ->
          api_response = coroutine.wrap ->
            coroutine.yield to_json {
              has_more: true
              data: {
                { id: "ch_one" }
                { id: "ch_two" }
              }
            }

            coroutine.yield to_json {
              has_more: false
              data: {
                { id: "ch_three" }
                { id: "ch_four" }
              }
            }

          results = [charge for charge in stripe\each_charge starting_after: "ch_zero"]
          assert.same {
            { id: "ch_one" }
            { id: "ch_two" }
            { id: "ch_three" }
            { id: "ch_four" }
          }, results

          assert_shape http_requests, types.shape {
            types.partial {
              method: "GET"
              url: url_shape {
                scheme: "https"
                query: query_string_shape {
                  limit: "50"
                  starting_after: "ch_zero"
                }
              }
            }

            types.partial {
              method: "GET"
              url: url_shape {
                scheme: "https"
                query: query_string_shape {
                  limit: "50"
                  starting_after: "ch_two"
                }
              }
            }

          }


    describe "accounts", ->
      api_request {
        path: "/accounts"
      }, ->
        stripe\list_accounts!

      api_request {
        path: "/accounts/act_leafo"
      }, ->
        stripe\get_account "act_leafo"

      api_request {
        method: "POST"
        path: "/accounts/act_leafo"
        body: {
          name: "boot zone"
        }
      }, ->
        stripe\update_account "act_leafo", {
          name: "boot zone"
        }

      api_request {
        method: "DELETE"
        path: "/accounts/act_cool"
      }, ->
        stripe\delete_account "act_cool"

      api_request {
        method: "POST"
        path: "/accounts"
        body: {
          email: "leafo@itch.zone"
          country: "ARCTIC"
          managed: "true"
        }
      }, ->
        stripe\create_account {
          email: "leafo@itch.zone"
          country: "ARCTIC"
        }

    describe "connect_url", ->
      it "builds url without state", ->
        assert_shape stripe\connect_url!, url_shape {
          scheme: "https"
          host: "connect.stripe.com"
          path: "/oauth/authorize"
          query: query_string_shape {
            response_type: "code"
            scope: "read_write"
            client_id: "client_id"
          }
        }

      it "builds url with state", ->
        assert_shape stripe\connect_url(state: "a b&c"), url_shape {
          query: query_string_shape {
            response_type: "code"
            scope: "read_write"
            client_id: "client_id"
            state: "a b&c"
          }
        }

    describe "deauthorize", ->
      it "deauthorizes connected account", ->
        api_response = '{"stripe_user_id": "acct_one"}'

        assert.same {
          {stripe_user_id: "acct_one"}
          200
        }, { stripe\deauthorize "acct_one" }

        req = assert http_requests[1]

        assert_shape req, types.shape {
          method: "POST"
          url: "https://connect.stripe.com/oauth/deauthorize"
          sink: types.function
          source: types.function
          protocol: types.nil
          headers: types.shape {
            "Host": "connect.stripe.com"
            "Authorization": "Basic Y2xpZW50X3NlY3JldDo="
            "Content-Type": "application/x-www-form-urlencoded"
            "Content-length": types.pattern "%d+"
          }
        }

        assert_shape req.source!, query_string_shape {
          client_id: "client_id"
          stripe_user_id: "acct_one"
        }

      it "returns oauth error", ->
        api_response = '{"error": "invalid_client", "error_description": "This application is not connected to stripe account acct_one"}'

        res, err = stripe\deauthorize "acct_one"
        assert.nil res
        assert.same "This application is not connected to stripe account acct_one", err

    describe "responses", ->
      it "returns error on transport failure", ->
        stripe.http = -> { request: -> nil, "connection refused" }

        for fn in *{
          -> stripe\get_charge "ch_one"
          -> stripe\oauth_token "ac_one"
          -> stripe\deauthorize "acct_one"
        }
          res, err = fn!
          assert.nil res
          assert.same "http request failed: connection refused", err

      it "returns error on non-json response", ->
        api_response = "<html>Bad Gateway</html>"

        for fn in *{
          -> stripe\get_charge "ch_one"
          -> stripe\oauth_token "ac_one"
          -> stripe\deauthorize "acct_one"
        }
          res, err = fn!
          assert.nil res
          assert.same "invalid response (status 200): <html>Bad Gateway</html>", err

      it "doesn't mutate params", ->
        params = { amount: 500 }
        stripe\create_charge params
        assert.same { amount: 500 }, params

    describe "refunds", ->
      api_request {
        method: "POST"
        path: "/refunds"
        body: {
          charge: "ch_cool"
        }
      }, ->
        stripe\refund_charge "ch_cool"

      api_request {
        method: "POST"
        path: "/refunds"
        body: {
          charge: "ch_cool"
          amount: "250"
          reason: "requested_by_customer"
        }
      }, ->
        stripe\refund_charge "ch_cool", {
          amount: 250
          reason: "requested_by_customer"
        }

      api_request {
        method: "POST"
        path: "/refunds"
        body: {
          payment_intent: "pi_cool"
          amount: "1000"
        }
      }, ->
        stripe\refund_payment_intent "pi_cool", {
          amount: 1000
        }

      api_request {
        name: "refund_charge with idempotency key"
        method: "POST"
        path: "/refunds"
        body: {
          charge: "ch_cool"
        }
        headers: {
          "Idempotency-Key": "refund-1"
        }
      }, ->
        stripe\refund_charge "ch_cool", nil, idempotency_key: "refund-1"

      api_request {
        name: "refund_payment_intent with idempotency key"
        method: "POST"
        path: "/refunds"
        body: {
          payment_intent: "pi_cool"
        }
        headers: {
          "Idempotency-Key": "refund-2"
        }
      }, ->
        stripe\refund_payment_intent "pi_cool", nil, idempotency_key: "refund-2"

    describe "transfers", ->
      api_request {
        method: "POST"
        path: "/transfers"
        body: {
          destination: "acct_one"
          currency: "USD"
          amount: "1000"
        }
      }, ->
        stripe\transfer "acct_one", "USD", 1000

      api_request {
        name: "transfer with idempotency key"
        method: "POST"
        path: "/transfers"
        body: {
          destination: "acct_one"
          currency: "USD"
          amount: "1000"
        }
        headers: {
          "Idempotency-Key": "payout-1"
        }
      }, ->
        stripe\transfer "acct_one", "USD", 1000, idempotency_key: "payout-1"

    describe "payment_intents", ->
      api_request {
        path: "/payment_intents?limit=20"
      }, ->
        stripe\list_payment_intents {
          limit: 20
        }

      api_request {
        path: "/payment_intents/pi_cool"
      }, ->
        stripe\get_payment_intent "pi_cool"

      api_request {
        path: "/payment_intents/pi_cool?expand%5B%5D=latest_charge"
      }, ->
        stripe\get_payment_intent "pi_cool", {
          "expand[]": "latest_charge"
        }

      api_request {
        method: "POST"
        path: "/payment_intents"
        body: {
          amount: "500"
          currency: "USD"
          confirm: "true"
          confirmation_token: "ctoken_123"
          application_fee_amount: "50"
          "metadata[purchase_id]": "1234"
        }
      }, ->
        stripe\create_payment_intent {
          amount: 500
          currency: "USD"
          confirm: true
          confirmation_token: "ctoken_123"
          application_fee_amount: 50
          "metadata[purchase_id]": "1234"
        }

      api_request {
        method: "POST"
        path: "/payment_intents/pi_cool"
        body: {
          "metadata[purchase_id]": "1234"
        }
      }, ->
        stripe\update_payment_intent "pi_cool", {
          "metadata[purchase_id]": "1234"
        }

      api_request {
        method: "POST"
        path: "/payment_intents/pi_cool/confirm"
        body: {
          confirmation_token: "ctoken_123"
        }
      }, ->
        stripe\confirm_payment_intent "pi_cool", {
          confirmation_token: "ctoken_123"
        }

      api_request {
        method: "POST"
        path: "/payment_intents/pi_cool/capture"
      }, ->
        stripe\capture_payment_intent "pi_cool"

      api_request {
        method: "POST"
        path: "/payment_intents/pi_cool/cancel"
      }, ->
        stripe\cancel_payment_intent "pi_cool"

      api_request {
        method: "POST"
        path: "/payment_intents/pi_cool/cancel"
        body: {
          cancellation_reason: "abandoned"
        }
      }, ->
        stripe\cancel_payment_intent "pi_cool", {
          cancellation_reason: "abandoned"
        }

      -- direct charge on a connected account
      api_request {
        method: "POST"
        path: "/payment_intents"
        headers: {
          "Stripe-Account": "acct_seller"
        }
        body: {
          amount: "500"
          currency: "USD"
          application_fee_amount: "50"
        }
      }, ->
        stripe\for_account_id("acct_seller")\create_payment_intent {
          amount: 500
          currency: "USD"
          application_fee_amount: 50
        }

    describe "setup_intents", ->
      api_request {
        path: "/setup_intents?limit=10"
      }, ->
        stripe\list_setup_intents {
          limit: 10
        }

      api_request {
        path: "/setup_intents/seti_cool"
      }, ->
        stripe\get_setup_intent "seti_cool"

      api_request {
        method: "POST"
        path: "/setup_intents"
        body: {
          customer: "cus_123"
          usage: "off_session"
        }
      }, ->
        stripe\create_setup_intent {
          customer: "cus_123"
          usage: "off_session"
        }

      api_request {
        method: "POST"
        path: "/setup_intents/seti_cool"
        body: {
          "metadata[user_id]": "99"
        }
      }, ->
        stripe\update_setup_intent "seti_cool", {
          "metadata[user_id]": "99"
        }

      api_request {
        method: "POST"
        path: "/setup_intents/seti_cool/confirm"
        body: {
          confirmation_token: "ctoken_123"
        }
      }, ->
        stripe\confirm_setup_intent "seti_cool", {
          confirmation_token: "ctoken_123"
        }

      api_request {
        method: "POST"
        path: "/setup_intents/seti_cool/cancel"
      }, ->
        stripe\cancel_setup_intent "seti_cool"

    describe "payment_methods", ->
      api_request {
        path: "/payment_methods/pm_cool"
      }, ->
        stripe\get_payment_method "pm_cool"

      api_request {
        method: "POST"
        path: "/payment_methods/pm_cool"
        body: {
          "billing_details[name]": "leafo"
        }
      }, ->
        stripe\update_payment_method "pm_cool", {
          "billing_details[name]": "leafo"
        }

      api_request {
        path: "/customers/cus_123/payment_methods?type=card"
      }, ->
        stripe\list_customer_payment_methods "cus_123", {
          type: "card"
        }

      api_request {
        method: "POST"
        path: "/payment_methods/pm_cool/attach"
        body: {
          customer: "cus_123"
        }
      }, ->
        stripe\attach_payment_method "pm_cool", "cus_123"

      api_request {
        method: "POST"
        path: "/payment_methods/pm_cool/detach"
      }, ->
        stripe\detach_payment_method "pm_cool"

    describe "search_charges", ->
      it "searches charges", ->
        assert.same {
          {hello: "world"}
          200
        }, { stripe\search_charges "email:'leafo@itch.zone'" }

        assert_shape http_requests[1], types.partial {
          method: "GET"
          url: url_shape {
            host: "api.stripe.com"
            path: "/v1/charges/search"
            query: query_string_shape {
              query: "email:'leafo@itch.zone'"
            }
          }
        }

      it "searches charges with page", ->
        stripe\search_charges "status:'failed'", {
          limit: 10
          page: "page_abc"
        }

        assert_shape http_requests[1], types.partial {
          url: url_shape {
            path: "/v1/charges/search"
            query: query_string_shape {
              query: "status:'failed'"
              limit: "10"
              page: "page_abc"
            }
          }
        }

    describe "confirmation_tokens", ->
      api_request {
        path: "/confirmation_tokens/ctoken_123"
      }, ->
        stripe\get_confirmation_token "ctoken_123"

    describe "checkout_sessions", ->
      api_request {
        method: "POST"
        path: "/checkout/sessions"
        body: {
          mode: "payment"
          success_url: "https://itch.io/success"
        }
      }, ->
        stripe\create_checkout_session {
          mode: "payment"
          success_url: "https://itch.io/success"
        }

      api_request {
        path: "/checkout/sessions/cs_cool"
      }, ->
        stripe\get_checkout_session "cs_cool"

    describe "balance_transactions", ->
      api_request {
        method: "GET"
        path: "/balance/history/txn_hello"
      }, ->
        stripe\get_balance_transaction "txn_hello"

      api_request {
        method: "GET"
        path: "/balance/history"
      }, ->
        stripe\list_balance_transactions!



