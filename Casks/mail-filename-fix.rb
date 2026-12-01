cask "mail-filename-fix" do
  version "1.2.0"
  sha256 "a55b8e312e95726c1a8ac1a0a78ec65c6fa6c1ae4e775ebb1000dc8538329063"

  url "https://github.com/borzov/MailFilenameFix/releases/download/v#{version}/MailFilenameFix-#{version}.zip"
  name "Mail Filename Fix"
  desc "Mail.app extension that fixes broken attachment filenames, winmail.dat, and encodings"
  homepage "https://github.com/borzov/MailFilenameFix"

  depends_on macos: :ventura

  app "Mail Filename Fix.app"

  uninstall quit: "com.borzov.MailFilenameFix"

  zap trash: [
    "~/Library/Containers/com.borzov.MailFilenameFix",
    "~/Library/Containers/com.borzov.MailFilenameFix.FilenameFixExtension",
  ]

  caveats <<~EOS
    Включите расширение: Почта → Настройки → Расширения → Filename Fix,
    затем перезапустите Почту.
  EOS
end
