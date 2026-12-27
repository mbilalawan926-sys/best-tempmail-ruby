# frozen_string_literal: true

require "json"
require "socket"
require "uri"

# A tiny HTTP server for tests, standard library only. Each test supplies a
# handler that receives a Request and returns [status, headers, body]; every
# request is recorded so a test can assert on exactly what was sent.
class MockServer
  Request = Struct.new(:method, :path, :query, :headers, :body, keyword_init: true) do
    def json = JSON.parse(body)
  end

  attr_reader :requests

  def initialize(&handler)
    @handler = handler
    @requests = []
    @server = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new { loop { serve(@server.accept) } }
  end

  def url = "http://127.0.0.1:#{@server.addr[1]}/v1"
  def paths = @requests.map(&:path)

  def stop
    @thread.kill
    @server.close
  end

  def self.json(status, obj, headers = {}) = [status, { "Content-Type" => "application/json" }.merge(headers), JSON.generate(obj)]

  private

  def serve(sock)
    line = sock.gets or return sock.close
    method, target, = line.split(" ")
    headers = {}
    while (h = sock.gets) && h != "\r\n"
      k, v = h.split(":", 2)
      headers[k.strip.downcase] = v.strip
    end
    body = headers["content-length"] ? sock.read(headers["content-length"].to_i) : ""
    uri = URI.parse(target)
    query = uri.query ? URI.decode_www_form(uri.query).to_h : {}
    req = Request.new(method: method, path: uri.path, query: query, headers: headers, body: body)
    @requests << req
    status, out_headers, out_body = @handler.call(req)
    out_body = out_body.to_s.b
    sock.write("HTTP/1.1 #{status} X\r\n")
    out_headers.merge("Content-Length" => out_body.bytesize.to_s, "Connection" => "close").each do |k, v|
      sock.write("#{k}: #{v}\r\n")
    end
    sock.write("\r\n")
    sock.write(out_body)
  rescue StandardError => e
    warn "mock server: #{e.class}: #{e.message}"
  ensure
    sock.close unless sock.closed?
  end
end
