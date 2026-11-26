import Foundation

public enum BaristaSyntaxToken: Equatable, Sendable {
  case comment, string, number, keyword, label
}

public struct BaristaSyntaxSpan: Equatable, Sendable {
  public let range: NSRange
  public let token: BaristaSyntaxToken

  public init(range: NSRange, token: BaristaSyntaxToken) {
    self.range = range
    self.token = token
  }
}

public struct BaristaSyntax: @unchecked Sendable {
  private struct Rule {
    let regex: NSRegularExpression
    let token: BaristaSyntaxToken
    var group = 0
  }

  private let lexical: NSRegularExpression
  private let rules: [Rule]

  public static func of(fileName: String) -> BaristaSyntax? {
    let lower = URL(fileURLWithPath: fileName).lastPathComponent.lowercased()
    switch lower {
    case ".zshrc", ".zshenv", ".zprofile", ".bashrc", ".bash_profile", ".profile",
         "yabairc", ".yabairc", "skhdrc", ".skhdrc", "makefile", "gnumakefile",
         "dockerfile", "brewfile", "justfile", "cmakelists.txt", ".gitignore",
         ".gitattributes", ".env", ".envrc", "podfile", "gemfile":
      return hashes
    default:
      let ext = (lower as NSString).pathExtension
      return of(extension: ext)
    }
  }

  public static func of(extension ext: String) -> BaristaSyntax? {
    switch ext.lowercased() {
    case "asm", "s", "inc", "a65":
      return asm
    case "swift", "c", "h", "cc", "cpp", "hpp", "m", "mm", "js", "jsx", "ts", "tsx",
         "mjs", "cjs", "rs", "go", "java", "kt", "kts", "cs", "zig", "css", "scss",
         "json", "jsonc", "jsonl", "ndjson", "proto":
      return slashes
    case "py", "sh", "bash", "zsh", "fish", "rb", "toml", "yaml", "yml", "conf",
         "cmake", "pl", "r", "tf", "nix":
      return hashes
    case "lua", "sql":
      return dashes
    case "el", "lisp", "scm", "clj", "cljs":
      return lisp
    case "html", "htm", "xml", "plist", "svg", "xhtml":
      return markup
    default:
      return nil
    }
  }

  public func spans(_ text: String) -> [BaristaSyntaxSpan] {
    let length = (text as NSString).length
    guard length > 0 else { return [] }
    let whole = NSRange(location: 0, length: length)
    var taken = IndexSet()
    var spans: [BaristaSyntaxSpan] = []
    for match in lexical.matches(in: text, range: whole) {
      let token: BaristaSyntaxToken = match.range(at: 1).location != NSNotFound ? .comment : .string
      if let swiftRange = Range(match.range) {
        spans.append(BaristaSyntaxSpan(range: match.range, token: token))
        taken.insert(integersIn: swiftRange)
      }
    }
    for rule in rules {
      for match in rule.regex.matches(in: text, range: whole) {
        let range = match.range(at: rule.group)
        guard range.location != NSNotFound, range.length > 0,
              let swiftRange = Range(range),
              !taken.intersects(integersIn: swiftRange) else { continue }
        spans.append(BaristaSyntaxSpan(range: range, token: rule.token))
        taken.insert(integersIn: swiftRange)
      }
    }
    return spans.sorted { $0.range.location < $1.range.location }
  }

  private init(comment: String, strings: String = #""(?:[^"\\\n]|\\.)*""#, rules: [Rule]) {
    lexical = Self.regex("(\(comment))|(\(strings))")
    self.rules = rules
  }

  private static func regex(_ pattern: String, caseless: Bool = false) -> NSRegularExpression {
    try! NSRegularExpression(
      pattern: pattern,
      options: caseless ? [.anchorsMatchLines, .caseInsensitive] : .anchorsMatchLines
    )
  }

  private static func words(_ list: String) -> String {
    list.split(separator: " ").joined(separator: "|")
  }

  private static let asm: BaristaSyntax = {
    let mnemonics = words("""
      ADC AND ASL BCC BCS BEQ BIT BMI BNE BPL BRA BRK BRL BVC BVS CLC CLD CLI CLV CMP COP CPX CPY DEC DEX DEY \
      EOR INC INX INY JML JMP JSL JSR LDA LDX LDY LSR MVN MVP NOP ORA PEA PEI PER PHA PHB PHD PHK PHP PHX PHY \
      PLA PLB PLD PLP PLX PLY REP ROL ROR RTI RTL RTS SBC SEC SED SEI SEP STA STP STX STY STZ TAX TAY TCD TCS \
      TDC TRB TSB TSC TSX TXA TXS TXY TYA TYX WAI WDM XBA XCE
      """)
    let directives = words("""
      org base incsrc incbin db dw dl dd fill fillbyte pad padbyte skip macro endmacro if elseif else endif \
      while endwhile for endfor namespace pushpc pullpc pushbase pullbase assert print warnpc warn error \
      freespace freecode freedata autoclean prot table cleartable pushtable pulltable arch lorom hirom \
      exlorom exhirom sa1rom fullsa1rom sfxrom norom function struct endstruct check bank optimize \
      includefrom includeonce math rep
      """)
    return SyntaxDef.asm(comment: ";.*", rules: [
      Rule(regex: regex(#"^[ \t]*(\.?[A-Za-z_@][\w.]*:|\.[A-Za-z_]\w*|[+-]+(?=\s|$))"#), token: .label, group: 1),
      Rule(regex: regex(#"^[ \t]*(\#(directives))\b"#, caseless: true), token: .keyword, group: 1),
      Rule(regex: regex(#"(?<![\w.!%])(?:\#(mnemonics))(?:\.[bwl])?(?!\w)"#, caseless: true), token: .keyword),
      Rule(regex: regex(#"[!%][A-Za-z_]\w*"#), token: .label),
      Rule(regex: regex(#"#?\$[0-9A-Fa-f]+\b|#?%[01]+\b|#?\b\d+\b"#), token: .number),
    ])
  }()

  private enum SyntaxDef {
    static func asm(comment: String, rules: [Rule]) -> BaristaSyntax {
      BaristaSyntax(comment: comment, rules: rules)
    }
  }

  private static let keywords = words("""
    if else elif for while do return func function fn let var const class struct enum protocol interface \
    import from export package use def lambda in not and or is switch case default break continue true false \
    nil null None True False self this static public private fileprivate internal guard try catch throw \
    throws async await yield new delete type typealias impl trait pub mut match where with as then fi done \
    esac local extension override final defer select insert update delete into values join on group order by \
    limit create table primary key not exists
    """)
  private static let common = [
    Rule(regex: regex(#"\b(?:\#(keywords))\b"#), token: .keyword),
    Rule(regex: regex(#"\b(?:0[xX][0-9A-Fa-f]+|\d+(?:\.\d+)?)\b"#), token: .number),
  ]
  private static let quoted = #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'"#
  private static let slashes = BaristaSyntax(comment: #"//.*|/\*[\s\S]*?\*/"#, strings: quoted, rules: common)
  private static let hashes = BaristaSyntax(comment: "#.*", strings: quoted, rules: common)
  private static let dashes = BaristaSyntax(comment: "--.*", strings: quoted, rules: common)
  private static let markup = BaristaSyntax(
    comment: #"<!--[\s\S]*?-->"#,
    strings: quoted,
    rules: [
      Rule(regex: regex(#"</?[A-Za-z][A-Za-z0-9:_-]*"#), token: .keyword),
      Rule(regex: regex(#"\b[A-Za-z_:][A-Za-z0-9_.:-]*(?==)"#), token: .label),
      Rule(regex: regex(#"\b\d+(?:\.\d+)?\b"#), token: .number),
    ]
  )
  private static let lisp = BaristaSyntax(comment: ";.*", rules: [
    Rule(regex: regex(#"(?<=\()(?:defun|defmacro|defvar|defcustom|defconst|setq|setq-local|let\*?|lambda|if|when|unless|cond|progn|require|provide|use-package|define-key|add-hook|with-eval-after-load)(?=[\s)])"#),
         token: .keyword),
    Rule(regex: regex(#"(?<![\w-])-?\d+(?:\.\d+)?(?![\w-])"#), token: .number),
  ])
}
