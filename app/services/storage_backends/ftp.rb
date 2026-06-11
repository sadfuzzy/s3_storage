require 'net/ftp'
require 'stringio'

module StorageBackends
  class Ftp < Base
    def initialize(
      host:     ENV.fetch('FTP_HOST'),
      port:     ENV.fetch('FTP_PORT', '21').to_i,
      username: ENV.fetch('FTP_USER'),
      password: ENV.fetch('FTP_PASSWORD'),
      path:     ENV.fetch('FTP_PATH', '/')
    )
      @host     = host
      @port     = port
      @username = username
      @password = password
      @path     = path
    end

    def upload(id, binary_data)
      validate_id!(id)
      connect do |ftp|
        ftp.chdir(@path)
        io = StringIO.new(binary_data.b)
        ftp.storbinary("STOR #{id}.bin", io, Net::FTP::DEFAULT_BLOCKSIZE)
      end
    end

    def download(id)
      validate_id!(id)
      connect do |ftp|
        ftp.chdir(@path)
        buf = String.new('', encoding: 'BINARY')
        ftp.retrbinary("RETR #{id}.bin", Net::FTP::DEFAULT_BLOCKSIZE) do |chunk|
          buf << chunk
        end
        buf
      end
    end

    private

    def connect
      Net::FTP.open(@host, port: @port) do |ftp|
        ftp.passive = true
        ftp.login(@username, @password)
        yield ftp
      end
    end
  end
end
