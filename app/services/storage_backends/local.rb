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

    def file_path(id)
      hex  = id.tr('-', '')
      dir1 = hex[0..1]
      dir2 = hex[2..3]
      File.join(@base_path, dir1, dir2, "#{id}.bin")
    end
  end
end
