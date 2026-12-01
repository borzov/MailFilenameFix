cask "mail-filename-fix" do
  version "1.2.1"
  sha256 "4cfaf1fecd173d5006c393eab7a45ac9a4932e21fb43f6434fb53d6ad508865e"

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
