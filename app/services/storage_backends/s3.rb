require 'digest'
require 'net/http'
require 'openssl'
require 'uri'

module StorageBackends
  class S3 < Base
    ALGORITHM = 'AWS4-HMAC-SHA256'.freeze

    def initialize(
      bucket:            ENV.fetch('S3_BUCKET'),
      region:            ENV.fetch('S3_REGION', 'us-east-1'),
      endpoint:          ENV['S3_ENDPOINT'],
      access_key_id:     ENV.fetch('S3_ACCESS_KEY_ID'),
      secret_access_key: ENV.fetch('S3_SECRET_ACCESS_KEY')
    )
      @bucket            = bucket
      @region            = region
      @endpoint          = endpoint || "https://s3.#{region}.amazonaws.com"
      @access_key_id     = access_key_id
      @secret_access_key = secret_access_key
    end

    def upload(id, binary_data)
      validate_id!(id)
      uri     = object_uri(id)
      headers = sign('PUT', uri, { 'host' => uri.host }, binary_data)

      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
        req      = Net::HTTP::Put.new(uri)
        headers.each { |k, v| req[k] = v }
        req.body = binary_data
        http.request(req)
      end

      raise "S3 upload failed: #{response.code} #{response.body}" unless response.is_a?(Net::HTTPSuccess)
    end

    def download(id)
      validate_id!(id)
      uri     = object_uri(id)
      headers = sign('GET', uri, { 'host' => uri.host }, '')

      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
        req = Net::HTTP::Get.new(uri)
        headers.each { |k, v| req[k] = v }
        http.request(req)
      end

      raise "S3 download failed: #{response.code}" unless response.is_a?(Net::HTTPSuccess)
      response.body.b
    end

    private

    def object_uri(id)
      URI.parse("#{@endpoint}/#{@bucket}/#{id}")
    end

    def sign(method, uri, extra_headers, body)
      now       = Time.now.utc
      date_time = now.strftime('%Y%m%dT%H%M%SZ')
      date_only = now.strftime('%Y%m%d')
      body_hash = Digest::SHA256.hexdigest(body.is_a?(String) ? body.b : body.to_s)

      headers = extra_headers.merge(
        'x-amz-date'           => date_time,
        'x-amz-content-sha256' => body_hash,
      )

      signed_keys       = headers.keys.map(&:downcase).sort
      canonical_headers = signed_keys.map { |k| "#{k}:#{headers[k].strip}" }.join("\n") + "\n"
      signed_headers    = signed_keys.join(';')

      canonical_request = [
        method.upcase,
        uri.path.empty? ? '/' : uri.path,
        uri.query.to_s.split('&').sort.join('&'),
        canonical_headers,
        signed_headers,
        body_hash,
      ].join("\n")

      credential_scope = "#{date_only}/#{@region}/s3/aws4_request"
      string_to_sign   = [
        ALGORITHM,
        date_time,
        credential_scope,
        Digest::SHA256.hexdigest(canonical_request),
      ].join("\n")

      signing_key   = hmac(hmac(hmac(hmac("AWS4#{@secret_access_key}", date_only), @region), 's3'), 'aws4_request')
      signature     = OpenSSL::HMAC.hexdigest('SHA256', signing_key, string_to_sign)
      authorization = "#{ALGORITHM} Credential=#{@access_key_id}/#{credential_scope}, " \
                      "SignedHeaders=#{signed_headers}, Signature=#{signature}"

      headers.merge('Authorization' => authorization)
    end

    def hmac(key, data)
      OpenSSL::HMAC.digest('SHA256', key, data)
    end
  end
end
