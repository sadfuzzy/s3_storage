require 'rails_helper'

RSpec.describe 'V1 Blobs API', type: :request do
  let(:auth_headers) { { 'Authorization' => 'Bearer test-api-token' } }
  let(:json_headers) { auth_headers.merge('Content-Type' => 'application/json') }
  let(:id)           { UuidV7.generate }
  let(:binary)       { "test\x00binary".b }
  let(:encoded)      { Base64.strict_encode64(binary) }

  describe 'authentication' do
    it 'returns 401 when Authorization header is missing' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: { 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 401 when token is wrong' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: { 'Authorization' => 'Bearer wrong-token', 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 401 for a non-Bearer scheme' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: { 'Authorization' => 'Basic dXNlcjpwYXNz', 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
