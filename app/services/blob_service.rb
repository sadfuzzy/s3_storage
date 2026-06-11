class BlobService
  def initialize(
    backend:,
    backend_name: ENV.fetch('STORAGE_BACKEND', 'local'),
    resolver:     StorageBackends::Resolver
  )
    @backend      = backend
    @backend_name = backend_name
    @resolver     = resolver
    raise ArgumentError, "backend must respond to :upload and :download" \
      unless @backend.respond_to?(:upload) && @backend.respond_to?(:download)
  end

  def store(id:, binary_data:)
    ActiveRecord::Base.transaction do
      BlobMetadata.create!(
        id:              id,
        size:            binary_data.bytesize,
        storage_backend: @backend_name,
      )
      @backend.upload(id, binary_data)
    end
  end

  def retrieve(id:)
    metadata    = BlobMetadata.find(id)
    backend     = @resolver.call(metadata.storage_backend)
    binary_data = backend.download(id)
    {
      data:       binary_data,
      size:       metadata.size,
      created_at: metadata.created_at,
    }
  end
end
