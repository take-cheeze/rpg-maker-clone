#!/usr/bin/env ruby
# frozen_string_literal: true

# Static file server for the Emscripten build, with the headers a plain file server cannot add:
#
#   * `SourceMap:` on .js/.wasm responses, so browser devtools find `<file>.map` even when the inline
#     `//# sourceMappingURL=` comment is stripped;
#   * the COOP/COEP pair Emscripten's SharedArrayBuffer / pthreads builds require (--no-coep omits it).
#
# Usage:
#   ruby scripts/serve.rb [directory] [--port PORT] [--no-coep]
#
# `directory` defaults to the current directory; point it at the build directory holding index.html, e.g.
#   ruby scripts/serve.rb wasm-build --port 8000
#
# A socket server rather than WEBrick, which left the standard library in Ruby 3.0 and is not in the Gemfile.
require 'cgi'
require 'optparse'
require 'socket'
require 'time'

MIME = {
  '.html' => 'text/html', '.htm' => 'text/html', '.js' => 'text/javascript', '.mjs' => 'text/javascript',
  '.wasm' => 'application/wasm', '.json' => 'application/json', '.webmanifest' => 'application/manifest+json',
  '.css' => 'text/css', '.txt' => 'text/plain', '.xml' => 'text/xml', '.svg' => 'image/svg+xml',
  '.png' => 'image/png', '.jpg' => 'image/jpeg', '.jpeg' => 'image/jpeg', '.gif' => 'image/gif',
  '.bmp' => 'image/bmp', '.webp' => 'image/webp', '.ico' => 'image/vnd.microsoft.icon',
  '.ogg' => 'audio/ogg', '.mp3' => 'audio/mpeg', '.wav' => 'audio/x-wav', '.mid' => 'audio/midi',
  '.midi' => 'audio/midi', '.m4a' => 'audio/mp4', '.woff' => 'font/woff', '.woff2' => 'font/woff2',
  '.ttf' => 'font/ttf', '.otf' => 'font/otf', '.zip' => 'application/zip'
}.freeze
REASONS = { 200 => 'OK', 301 => 'Moved Permanently', 304 => 'Not Modified' }.freeze
# [reason, explanation] for the error page, worded as http.server words them.
ERRORS = { 400 => ['Bad request syntax', 'Bad request syntax or unsupported method'],
           404 => ['File not found', 'Nothing matches the given URI'],
           501 => ['Unsupported method', 'Server does not support this operation'] }.freeze
ERROR_PAGE = <<~HTML
  <!DOCTYPE HTML>
  <html lang="en">
      <head>
          <meta charset="utf-8">
          <title>Error response</title>
      </head>
      <body>
          <h1>Error response</h1>
          <p>Error code: %<code>d</p>
          <p>Message: %<message>s.</p>
          <p>Error code explanation: %<code>d - %<explain>s.</p>
      </body>
  </html>
HTML

# One request on one connection (HTTP/1.0: the connection closes after the response).
class Handler
  def initialize(sock, root, coep)
    @sock = sock
    @root = root
    @coep = coep
  end

  def handle
    request_line = @sock.gets("\r\n", 65_537)&.chomp or return
    headers = read_headers
    @method, @path, = request_line.split(' ', 3)
    return error(400) unless @path
    return error(501, "Unsupported method (#{@method.inspect.tr('"', "'")})") unless %w[GET HEAD].include?(@method)

    serve(headers)
  ensure
    @sock.close
  end

  private

  def read_headers
    headers = {}
    while (line = @sock.gets("\r\n", 65_537)&.chomp) && !line.empty?
      name, value = line.split(':', 2)
      headers[name.strip.downcase] = value.to_s.strip if value
    end
    headers
  end

  def serve(headers)
    url_path, query = @path.split('?', 2)
    url_path = url_path.split('#', 2).first
    fs = local_path(url_path)
    if File.directory?(fs)
      unless url_path.end_with?('/')
        return respond(301, { 'Location' => "#{url_path}/#{"?#{query}" if query}", 'Content-Length' => '0' })
      end

      index = %w[index.html index.htm].map { |n| File.join(fs, n) }.find { |p| File.file?(p) }
      return listing(fs, url_path) unless index

      fs = index
    elsif url_path.end_with?('/') || !File.file?(fs)
      return error(404)
    end
    send_file(fs, headers)
  end

  # Percent-decodes the path and drops `..`, so a request never leaves the served directory.
  def local_path(url_path)
    parts = CGI.unescape(url_path.gsub('+', '%2B')).split('/').reject { |p| p.empty? || p == '.' || p == '..' }
    File.join(@root, *parts)
  end

  def send_file(path, headers)
    stat = File.stat(path)
    if (since = headers['if-modified-since']) && !headers.key?('if-none-match')
      begin
        return respond(304) if stat.mtime.to_i <= http_date(since).to_i
      rescue ArgumentError
        nil # an unparsable date sends the file, as http.server does
      end
    end
    type = MIME.fetch(File.extname(path).downcase, 'application/octet-stream')
    respond(200, { 'Content-type' => type, 'Content-Length' => stat.size.to_s,
                   'Last-Modified' => stat.mtime.httpdate })
    IO.copy_stream(path, @sock) unless @method == 'HEAD'
  end

  # Escapes &, < and > only, as http.server's pages do (html.escape quote=False).
  def escape_text(text)
    text.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')
  end

  def http_date(text)
    Time.httpdate(text)
  rescue ArgumentError
    Time.rfc2822(text)
  end

  def listing(dir, url_path)
    title = "Directory listing for #{escape_text(CGI.unescape(url_path))}"
    items = Dir.children(dir).sort_by(&:downcase).map do |name|
      shown = File.directory?(File.join(dir, name)) ? "#{name}/" : name
      %(<li><a href="#{CGI.escape(shown).gsub('%2F', '/').gsub('+', '%20')}">#{escape_text(shown)}</a></li>)
    end
    body = "<!DOCTYPE HTML>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<title>#{title}</title>\n" \
           "</head>\n<body>\n<h1>#{title}</h1>\n<hr>\n<ul>\n#{items.join("\n")}\n</ul>\n<hr>\n</body>\n</html>\n"
    respond(200, { 'Content-type' => 'text/html; charset=utf-8', 'Content-Length' => body.bytesize.to_s })
    @sock.write(body) unless @method == 'HEAD'
  end

  def error(code, message = ERRORS[code][0])
    body = format(ERROR_PAGE, code: code, message: escape_text(message), explain: ERRORS[code][1])
    respond(code, { 'Connection' => 'close', 'Content-Type' => 'text/html;charset=utf-8',
                    'Content-Length' => body.bytesize.to_s }, reason: message)
    @sock.write(body) unless @method == 'HEAD'
  end

  def respond(code, fields = {}, reason: REASONS[code])
    $stderr.puts %(#{@sock.peeraddr[3]} - - [#{Time.now.strftime('%d/%b/%Y %H:%M:%S')}] "#{@method} #{@path}" #{code} -)
    head = +"HTTP/1.0 #{code} #{reason}\r\nServer: serve.rb Ruby/#{RUBY_VERSION}\r\nDate: #{Time.now.httpdate}\r\n"
    fields.each { |k, v| head << "#{k}: #{v}\r\n" }
    path = @path.to_s.split('?', 2).first
    head << "SourceMap: #{path}.map\r\n" if path.end_with?('.js', '.wasm')
    # Required for SharedArrayBuffer / Emscripten pthreads builds.
    head << "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Embedder-Policy: require-corp\r\n" if @coep
    @sock.write("#{head}\r\n")
  end
end

port = 8000
coep = true
OptionParser.new do |o|
  o.banner = 'usage: serve.rb [directory] [--port PORT] [--no-coep]'
  o.on('--port PORT', Integer, 'port to listen on (default: 8000)') { |v| port = v }
  o.on('--no-coep', 'omit the COOP/COEP headers') { coep = false }
end.parse!
dir = ARGV.fetch(0, '.')
abort "serve.rb: #{dir}: not a directory" unless File.directory?(dir)

server = TCPServer.new('0.0.0.0', port)
puts "serving '#{dir}' on http://localhost:#{port}"
$stdout.flush
begin
  loop do
    sock = server.accept
    Thread.new do
      Handler.new(sock, dir, coep).handle
    rescue SystemCallError, IOError => e
      warn "serve.rb: #{e.class}: #{e.message}" # a browser that hangs up mid-response
    end
  end
rescue Interrupt
  puts
end
