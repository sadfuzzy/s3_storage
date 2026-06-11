require 'digest'
require 'openssl'
require 'uri'

class AwsSigV4Signer
  ALGORITHM = 'AWS4-HMAC-SHA256'.freeze

  def initialize(access_key_id:, secret_access_key:, region:, service:)
    @access_key_id     = access_key_id
    @secret_access_key = secret_access_key
    @region            = region
    @service           = service
  end

  # Returns a new headers hash including x-amz-date, x-amz-content-sha256,
  # and Authorization. Merge these onto the HTTP request.
  def sign(method:, uri:, headers:, body: '')
    now       = Time.now.utc
    date_time = now.strftime('%Y%m%dT%H%M%SZ')
    date_only = now.strftime('%Y%m%d')

    body_hash   = Digest::SHA256.hexdigest(body.to_s)
    all_headers = headers.merge(
      'x-amz-date'           => date_time,
      'x-amz-content-sha256' => body_hash,
    )

    canonical_request = build_canonical_request(method, uri, all_headers, body_hash)
    credential_scope  = "#{date_only}/#{@region}/#{@service}/aws4_request"
    string_to_sign    = [
      ALGORITHM,
      date_time,
      credential_scope,
      Digest::SHA256.hexdigest(canonical_request),
    ].join("\n")

    signing_key   = derive_signing_key(date_only)
    signature     = OpenSSL::HMAC.hexdigest('SHA256', signing_key, string_to_sign)
    signed_hdrs   = sorted_header_keys(all_headers).join(';')
    authorization = "#{ALGORITHM} Credential=#{@access_key_id}/#{credential_scope}, " \
                    "SignedHeaders=#{signed_hdrs}, Signature=#{signature}"

    all_headers.merge('Authorization' => authorization)
  end

  private

  def build_canonical_request(method, uri_str, headers, body_hash)
    uri             = URI.parse(uri_str)
    canonical_uri   = uri.path.empty? ? '/' : uri.path
    canonical_query = uri.query.to_s.split('&').sort.join('&')

    [
      method.upcase,
      canonical_uri,
      canonical_query,
      canonical_headers_str(headers),
      sorted_header_keys(headers).join(';'),
      body_hash,
    ].join("\n")
  end

  def canonical_headers_str(headers)
    sorted_header_keys(headers).map { |k|
      "#{k}:#{headers.find { |hk, _| hk.downcase == k }[1].strip.gsub(/\s+/, ' ')}"
    }.join("\n") + "\n"
  end

  def sorted_header_keys(headers)
    headers.keys.map(&:downcase).sort
  end

  def derive_signing_key(date)
    k_date    = hmac("AWS4#{@secret_access_key}", date)
    k_region  = hmac(k_date, @region)
    k_service = hmac(k_region, @service)
    hmac(k_service, 'aws4_request')
  end

  def hmac(key, data)
    OpenSSL::HMAC.digest('SHA256', key, data)
  end
end
