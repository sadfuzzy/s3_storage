require 'spec_helper'
require 'time'
require_relative '../../lib/aws_sig_v4_signer'

RSpec.describe AwsSigV4Signer do
  let(:signer) do
    described_class.new(
      access_key_id:     'AKIDEXAMPLE',
      secret_access_key: 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY',
      region:            'us-east-1',
      service:           'service'
    )
  end

  describe '#sign' do
    before { allow(Time).to receive(:now).and_return(Time.parse('2015-08-30 12:36:00 UTC')) }

    let(:signed) do
      signer.sign(
        method:  'GET',
        uri:     'https://example.amazonaws.com/',
        headers: { 'host' => 'example.amazonaws.com' },
        body:    ''
      )
    end

    it 'sets x-amz-date in YYYYMMDDTHHMMSSZ format' do
      expect(signed['x-amz-date']).to eq('20150830T123600Z')
    end

    it 'sets x-amz-content-sha256 to SHA256 of the body' do
      # SHA256("") — well-known constant
      expect(signed['x-amz-content-sha256']).to eq(
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
      )
    end

    it 'sets x-amz-content-sha256 to SHA256 of a non-empty body' do
      result = signer.sign(
        method:  'PUT',
        uri:     'https://example.amazonaws.com/test',
        headers: { 'host' => 'example.amazonaws.com' },
        body:    'hello world'
      )
      require 'digest'
      expect(result['x-amz-content-sha256']).to eq(Digest::SHA256.hexdigest('hello world'))
    end

    it 'includes AWS4-HMAC-SHA256 algorithm in Authorization' do
      expect(signed['Authorization']).to start_with('AWS4-HMAC-SHA256 ')
    end

    it 'includes correct credential scope in Authorization' do
      expect(signed['Authorization']).to include(
        'Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request'
      )
    end

    it 'includes SignedHeaders in Authorization' do
      expect(signed['Authorization']).to match(/SignedHeaders=[\w;-]+/)
    end

    it 'includes a 64-character lowercase hex Signature' do
      sig = signed['Authorization'][/Signature=([0-9a-f]{64})/, 1]
      expect(sig).not_to be_nil
    end

    it 'produces identical Authorization for identical inputs (deterministic)' do
      r1 = signer.sign(method: 'GET', uri: 'https://example.amazonaws.com/', headers: { 'host' => 'example.amazonaws.com' }, body: '')
      r2 = signer.sign(method: 'GET', uri: 'https://example.amazonaws.com/', headers: { 'host' => 'example.amazonaws.com' }, body: '')
      expect(r1['Authorization']).to eq(r2['Authorization'])
    end

    it 'produces different signatures for different secrets' do
      other_signer = described_class.new(
        access_key_id:     'AKIDEXAMPLE',
        secret_access_key: 'different-secret-key',
        region:            'us-east-1',
        service:           'service'
      )
      other = other_signer.sign(method: 'GET', uri: 'https://example.amazonaws.com/', headers: { 'host' => 'example.amazonaws.com' }, body: '')
      expect(other['Authorization']).not_to eq(signed['Authorization'])
    end
  end

  describe 'AWS SigV4 test vector — signing key derivation' do
    it 'derives the correct signing key for the AWS 20150830 test vector' do
      # Inputs match the AWS SigV4 test suite fixture (date: 20150830, region: us-east-1, service: service).
      # Value verified by independent derivation:
      #   HMAC-SHA256("AWS4<secret>", date) -> HMAC(region) -> HMAC(service) -> HMAC("aws4_request")
      expected_hex = '938127b5336810ddb6a5d6af445fcac9e371f9ed418ed386b022aed82901be75'
      actual = signer.send(:derive_signing_key, '20150830')
      expect(actual.unpack1('H*')).to eq(expected_hex)
    end
  end
end
