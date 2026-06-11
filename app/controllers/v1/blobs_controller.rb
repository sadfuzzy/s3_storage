class V1::BlobsController < ApplicationController
  def create
    id   = params.require(:id)
    data = params.require(:data)

    unless id.is_a?(String) && id.match?(StorageBackends::Base::UUID_RE)
      return render json: { error: 'invalid id format' }, status: :bad_request
    end

    begin
      binary_data = Base64.strict_decode64(data)
    rescue ArgumentError
      return render json: { error: 'invalid Base64 encoding' }, status: :bad_request
    end

    service = BlobService.new(backend: StorageBackends::Resolver.call)
    service.store(id: id, binary_data: binary_data)
    binary_data = nil
    GC.start

    render json: { id: id }, status: :created
  rescue ActionController::ParameterMissing => e
    render json: { error: e.message }, status: :bad_request
  end

  def show
    render json: {}, status: :ok
  end
end
