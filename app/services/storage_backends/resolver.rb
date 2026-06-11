module StorageBackends
  module Resolver
    REGISTRY = {
      'local'    => 'StorageBackends::Local',
      'database' => 'StorageBackends::Database',
      'ftp'      => 'StorageBackends::Ftp',
      's3'       => 'StorageBackends::S3',
    }.freeze

    def self.call(key = ENV.fetch('STORAGE_BACKEND', 'local'))
      class_name = REGISTRY.fetch(key.to_s.downcase) do
        raise ArgumentError,
              "Unknown storage backend: #{key.inspect}. Valid: #{REGISTRY.keys.join(', ')}"
      end
      class_name.constantize.new
    end
  end
end
