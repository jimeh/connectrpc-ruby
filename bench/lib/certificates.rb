# frozen_string_literal: true

require "openssl"

module Bench
  # A throwaway CA and a 127.0.0.1 server certificate for TLS entries, as the
  # interop specs generate theirs. Written to a temporary directory outside
  # the results; nothing is trusted beyond the run.
  module Certificates
    module_function

    def write(dir)
      ca_key = OpenSSL::PKey::EC.generate("prime256v1")
      authority = certificate("CN=connectrpc-ruby bench CA", ca_key, ca_key, nil, ca: true)
      leaf_key = OpenSSL::PKey::EC.generate("prime256v1")
      leaf = certificate("CN=127.0.0.1", leaf_key, ca_key, authority, ca: false)
      files = { ca_file: File.join(dir, "ca.pem"), cert_file: File.join(dir, "server.pem"),
                key_file: File.join(dir, "server.key") }
      File.write(files[:ca_file], authority.to_pem)
      File.write(files[:cert_file], leaf.to_pem)
      File.write(files[:key_file], leaf_key.to_pem)
      files
    end

    def certificate(subject, key, signing_key, issuer, ca:) # rubocop:disable Naming/MethodParameterName
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = OpenSSL::BN.rand(64)
      cert.subject = OpenSSL::X509::Name.parse(subject)
      cert.issuer = issuer ? issuer.subject : cert.subject
      cert.public_key = key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + (7 * 86_400)
      extensions = OpenSSL::X509::ExtensionFactory.new
      extensions.subject_certificate = cert
      extensions.issuer_certificate = issuer || cert
      if ca
        cert.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
        cert.add_extension(extensions.create_extension("keyUsage", "keyCertSign,cRLSign", true))
      else
        cert.add_extension(extensions.create_extension("basicConstraints", "CA:FALSE", true))
        cert.add_extension(extensions.create_extension("subjectAltName", "IP:127.0.0.1", false))
        cert.add_extension(extensions.create_extension("extendedKeyUsage", "serverAuth", false))
      end
      cert.sign(signing_key, OpenSSL::Digest.new("SHA256"))
      cert
    end
  end
end
