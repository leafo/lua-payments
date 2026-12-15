import types from require "tableshape"
import extract_params, make_http, assert_shape from require "spec.helpers"

describe "paypal", ->
  describe "rest", ->
    describe "with client", ->
      local paypal, http_requests, http_fn

      before_each ->
        import PayPalRest from require "payments.paypal"
        http_fn, http_requests = make_http (req) ->
          json = require "cjson"
          req.sink json.encode {
            access_token: "ACCESS_TOKEN"
            expires_in: 100
          }

        paypal = PayPalRest {
          client_id: "123"
          secret: "shh"
        }

        paypal.http = http_fn

      assert_oauth_token_request = (req) ->
        assert (types.shape {
          method: "POST"
          source: types.function
          sink: types.function
          url: "https://api.paypal.com/v1/oauth2/token"
          headers: types.shape {
            Host: "api.paypal.com"
            Accept: "application/json"
            Authorization: "Basic MTIzOnNoaA=="
            "Content-length": "29"
            "Content-Type": "application/x-www-form-urlencoded"
            "Accept-Language": "en_US"
          }
        }) req

        assert.same {
          grant_type: "client_credentials"
        }, extract_params req.source!

      assert_api_requrest = (req, opts) ->
        assert (types.shape {
          method: opts.method
          sink: types.function
          source: opts.body and types.function
          url: opts.url
          headers: types.shape {
            Host: "api.paypal.com"
            Accept: "application/json"
            Authorization: "Bearer ACCESS_TOKEN"
            "Content-Type": if req.method == "POST"
              "application/json"
            "Accept-Language": "en_US"
            "Content-length": types.pattern("%d+")\is_optional!
          }
        }) req

        if opts.body
          source = req.source!
          import from_json from require "lapis.util"
          assert.same opts.body, from_json(source)

      it "makes request", ->
        paypal\get_payments!

        -- auth request, request for api call
        assert.same 2, #http_requests
        assert_oauth_token_request http_requests[1]

        assert_api_requrest http_requests[2], {
          method: "GET"
          url: "https://api.paypal.com/v1/payments/payment"
        }

      it "makes doesn't request oauth token twice", ->
        paypal\get_payments!
        paypal\get_payments!

        assert.same 3, #http_requests
        assert_oauth_token_request http_requests[1]

        for i=2,3
          assert_api_requrest http_requests[i], {
            method: "GET"
            url: "https://api.paypal.com/v1/payments/payment"
          }

      it "fetches new oauth token when expired", ->
        paypal\get_payments!
        paypal.last_token_time -= 200
        paypal\get_payments!

        assert.same 4, #http_requests
        assert_oauth_token_request http_requests[1]
        assert_oauth_token_request http_requests[3]

      describe "api calls", ->
        -- stub oauth request
        before_each ->
          paypal.last_token = {
            access_token: "ACCESS_TOKEN"
            expires_in: 5000
          }
          paypal.last_token_time = os.time!
          paypal.access_token = paypal.last_token.access_token

        it "sale_transaction", ->
          paypal\sale_transaction "TRANSACTION_ID"

          assert.same 1, #http_requests
          assert_api_requrest http_requests[1], {
            method: "GET"
            url: "https://api.paypal.com/v1/payments/sale/TRANSACTION_ID"
          }

        it "payout", ->
          paypal\payout {
            email: "leafo@example.com"
            amount: paypal\format_price 100, "USD"
            currency: "USD"
          }

          assert.same 1, #http_requests
          assert_api_requrest http_requests[1], {
            method: "POST"
            url: "https://api.paypal.com/v1/payments/payouts?sync_mode=true"
            body: {
              sender_batch_header: {
                email_subject: "You got a payout"
              }
              items: {
                {
                  amount: {
                    currency: "USD",
                    value: "1.00"
                  }
                  receiver: "leafo@example.com",
                  recipient_type: "EMAIL",
                  note: "Payout"
                }
              }
            }
          }


        it "create_checkout_order", ->
          paypal\create_checkout_order {
            intent: "sale"
            payer: {
              payment_method: "paypal"
            }

            application_context: {
              shipping_preference: "NO_SHIPPING"
            }

            transactions: {
              {
                amount: {
                  total: "$100.0"
                  currency: "USD"
                }

                description: "Ghost shoes"
                invoice_number: "200"
              }
            }
          }

          assert.same 1, #http_requests

          assert_api_requrest http_requests[1], {
            method: "POST"
            url: "https://api.paypal.com/v1/checkout/orders",
            body: {
              intent: "sale"
              payer: {
                payment_method: "paypal"
              }

              application_context: {
                shipping_preference: "NO_SHIPPING"
              }

              transactions: {
                {
                  amount: {
                    total: "$100.0"
                    currency: "USD"
                  }

                  description: "Ghost shoes"
                  invoice_number: "200"
                }
              }
            }
          }

        it "dispute_accept_claim", ->
          paypal.api_version = "v2"
          paypal\dispute_accept_claim "PP-D-1", note: "accepted"

          assert.same 1, #http_requests
          assert_api_requrest http_requests[1], {
            method: "POST"
            url: "https://api.paypal.com/v1/customer/disputes/PP-D-1/accept-claim"
            body: { note: "accepted" }
          }

        it "dispute_escalate", ->
          paypal.api_version = "v2"
          paypal\dispute_escalate "PP-D-1", note: "please review"

          assert.same 1, #http_requests
          assert_api_requrest http_requests[1], {
            method: "POST"
            url: "https://api.paypal.com/v1/customer/disputes/PP-D-1/escalate"
            body: { note: "please review" }
          }

        it "dispute_send_message", ->
          paypal.api_version = "v2"
          paypal\dispute_send_message "PP-D-1", message: "hello"

          assert.same 1, #http_requests
          assert_api_requrest http_requests[1], {
            method: "POST"
            url: "https://api.paypal.com/v1/customer/disputes/PP-D-1/send-message"
            body: { message: "hello" }
          }

        read_multipart = (req) ->
          ltn12 = require "ltn12"
          boundary = req.headers["Content-Type"]\match "^multipart/form%-data; boundary=(.+)$"
          assert.truthy boundary

          buffer = {}
          sink = ltn12.sink.table buffer
          assert ltn12.pump.all req.source, sink
          body = table.concat buffer
          assert.same tostring(#body), req.headers["Content-length"]

          delim = "--#{boundary}"
          assert.same "#{delim}--\r\n", body\sub -(#delim + 4)

          chunks = {}
          pos = 1
          while true
            s, e = body\find delim, pos, true
            break unless s
            table.insert chunks, body\sub(pos, s - 1) if s > 1
            pos = e + 1

          parts = {}
          for chunk in *chunks
            headers, content = chunk\match "^\r\n(.-)\r\n\r\n(.*)\r\n$"
            table.insert parts, {
              name: headers\match 'name="([^"]+)"'
              filename: headers\match 'filename="([^"]+)"'
              content_type: headers\match "Content%-Type: ([^\r]+)"
              :content
            }

          parts

        import from_json from require "lapis.util"

        it "dispute_provide_evidence without attachments", ->
          evidences = { { evidence_type: "OTHER", notes: "downloaded" } }
          paypal\dispute_provide_evidence "PP-D-1", evidences

          assert.same 1, #http_requests
          parts = read_multipart http_requests[1]
          assert.same 1, #parts
          assert.same "input", parts[1].name
          assert.same "application/json", parts[1].content_type
          assert.same { :evidences }, from_json parts[1].content

        it "dispute_provide_evidence with multiple attachments and custom headers", ->
          paypal.api_version = "v2"
          binary = string.rep "\0\255\r\n", 2048
          evidences = { { evidence_type: "PROOF_OF_FULFILLMENT", notes: "downloaded" } }
          paypal\dispute_provide_evidence "PP-D-1", evidences, {
            files: {
              { filename: "log.txt", content: "download log", content_type: "text/plain" }
              { filename: "data.bin", content: binary }
            }
            headers: { "PayPal-Auth-Assertion": "test-assertion" }
          }

          assert.same 1, #http_requests
          req = http_requests[1]
          assert.same "POST", req.method
          assert.same "https://api.paypal.com/v1/customer/disputes/PP-D-1/provide-evidence", req.url
          assert.same "test-assertion", req.headers["PayPal-Auth-Assertion"]

          parts = read_multipart req
          assert.same 3, #parts
          assert.same "input", parts[1].name
          assert.same "application/json", parts[1].content_type
          assert.same { :evidences }, from_json parts[1].content

          assert.same {
            name: "evidence-file"
            filename: "log.txt"
            content_type: "text/plain"
            content: "download log"
          }, parts[2]
          assert.same {
            name: "evidence-file"
            filename: "data.bin"
            content_type: "application/octet-stream"
            content: binary
          }, parts[3]

        it "rejects invalid multipart headers and non-string content", ->
          check_invalid = (field, value, message) ->
            file = { filename: "log.txt", content: "log" }
            file[field] = value
            upload = ->
              paypal\dispute_provide_evidence "PP-D-1", {{ evidence_type: "OTHER" }}, files: {file}
            assert.has_error upload, message

          check_invalid "name", "bad\nname", "invalid multipart name"
          check_invalid "name", 'bad"name', "invalid multipart name"
          check_invalid "filename", "bad\rname", "invalid multipart filename"
          check_invalid "filename", 'bad"name', "invalid multipart filename"
          check_invalid "filename", "bad\\name", "invalid multipart filename"
          check_invalid "content_type", "text/plain\r\nX-Test: 1", "invalid multipart content type"
          check_invalid "content", 123, "multipart part content must be a string"
          assert.same 0, #http_requests

        it "create_checkout_order with different api version", ->
          paypal.api_version = "v2"
          paypal\create_checkout_order {
            "intent": "CAPTURE",
            "purchase_units": {
              {
                "amount": {
                  "currency_code": "USD",
                  "value": "100.00"
                }
              }
            }
          }

          assert.same 1, #http_requests

          assert_api_requrest http_requests[1], {
            method: "POST"
            url: "https://api.paypal.com/v2/checkout/orders",
            body: {
              "intent": "CAPTURE",
              "purchase_units": {
                {
                  "amount": {
                    "currency_code": "USD",
                    "value": "100.00"
                  }
                }
              }
            }
          }

