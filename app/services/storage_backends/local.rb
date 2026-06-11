require 'fileutils'

module StorageBackends
  class Local < Base
    def initialize(base_path: ENV.fetch('LOCAL_STORAGE_PATH', '/tmp/moyasar_storage'))
      @base_path = base_path
    end

    def upload(id, binary_data)
      path = file_path(id)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, binary_data)
    end

    def download(id)
      path = file_path(id)
      raise "Blob not found: #{id}" unless File.exist?(path)
      File.binread(path)
    end

    private

    UUID_RE = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

    def file_path(id)
      raise ArgumentError, "invalid blob id: #{id.inspect}" unless id.is_a?(String) && id.match?(UUID_RE)

      hex  = id.tr('-', '').downcase
      dir1 = hex[0..1]
      dir2 = hex[2..3]
      candidate     = File.join(@base_path, dir1, dir2, "#{id}.bin")
      base_expanded = File.expand_path(@base_path)
      unless File.expand_path(candidate).start_with?("#{base_expanded}#{File::SEPARATOR}")
        raise ArgumentError, "path traversal detected for id: #{id.inspect}"
      end

      candidate
    end
  end
end
