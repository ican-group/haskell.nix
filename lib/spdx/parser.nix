let String = { mempty = ""; mappend = a: b: a + b; };
    pair = a: b: { _1 = a; _2 = b; };
    Pair = { pure = s: pair String.mempty s;
             mappend = a: b: pair (String.mappend a._1 b._1) b._2;
           };
in with builtins; rec {
  # Parser a = String -> [(a, String)]
  string = str: s:
    let strL = stringLength str;
        sL = stringLength s;
    in if str == substring 0 strL s
       then [ (pair str (substring strL sL s)) ]
       else [];

  regex = capture_groups: re: s:
    let result = match "(${re})(.*)" s;
    in if result == null
       then []
       else [ (pair (elemAt result 0) (elemAt result (1 + capture_groups))) ];

  # Left-biased choice
  choice = cs: s:
    if cs == []
    then []
    else let c = head cs;
             cs' = tail cs;
             result = c s;
         in if result == []
            then choice cs' s
            else result;

  optional = p: s:
    let result = p s;
    in if result == []
      then [ (Pair.pure s) ]
      else result;

  chain = ps: s:
    if ps == []
    then [ (Pair.pure s) ]
    else let p = head ps;
             ps' = tail ps;
             result = p s;
         in if result == []
            then []
            else let r = head result;
                     rest = chain ps' r._2;
                 in if rest == []
                    then []
                    else let r' = head rest;
                         in [ (Pair.mappend r r') ];

  idstring = regex 0 "[-.0-9a-zA-Z]+";

  license-ref = let documentref = chain [ (string "DocumentRef-")
                                          idstring
                                          (string ":")
                                        ];
    in chain [
      (optional documentref)
      (string "LicenseRef-")
      idstring
    ];

  # A license: `{ id; plus; }`, `plus` being whether it ends in `+` (a
  # LicenseRef cannot).
  simple-expression = choice [
    (s: map (r: pair { id = r._1; plus = false; } r._2) (license-ref s))
    (s: let result = idstring s;
        in if result == []
           then []
           else let r = head result;
                    plus = string "+" r._2;
                in if plus == []
                   then [ (pair { id = r._1; plus = false; } r._2) ]
                   else [ (pair { id = r._1; plus = true; } (head plus)._2) ])
  ];

  # A license with or without an exception (`{ license; exception; }`), or a
  # parenthesized expression.
  atom = choice [
    (s: let result = simple-expression s;
        in if result == []
           then []
           else let r = head result;
                    withOp = string " WITH " r._2;
                    exception = if withOp == [] then [] else idstring (head withOp)._2;
                in if exception == []
                   then result
                   else [ (pair { license = r._1; exception = (head exception)._1; }
                                (head exception)._2) ])
    (s: let openParen = string "(" s;
        in if openParen == []
           then []
           else let result = or-expression (head openParen)._2;
                in if result == []
                   then []
                   else let r = head result;
                            closeParen = string ")" r._2;
                        in if closeParen == []
                           then []
                           else [ (pair r._1 (head closeParen)._2) ])
  ];

  # One or more `p` separated by `sep`, as a list.  A `sep` not followed by
  # a `p` is left unparsed.
  sepBy1 = p: sep: s:
    let more = items: rest:
          let afterSep = sep rest;
              item = if afterSep == [] then [] else p (head afterSep)._2;
          in if item == []
             then pair items rest
             else more (items ++ [ (head item)._1 ]) (head item)._2;
        result = p s;
    in if result == []
       then []
       else [ (more [ (head result)._1 ] (head result)._2) ];

  # Operands joined by an operator, as `{ operator; operands; }` when there
  # is more than one.
  joined = operator: p: s:
    map (r: if length r._1 == 1
            then pair (head r._1) r._2
            else pair { inherit operator; operands = r._1; } r._2)
        (sepBy1 p (string " ${operator} ") s);

  # WITH binds tighter than AND, and AND tighter than OR.
  and-expression = joined "AND" atom;
  or-expression = joined "OR" and-expression;

  # The parse tree of a whole license expression, or null when the string is
  # not one.
  expression = s:
    let result = or-expression s;
    in if result == [] || (head result)._2 != ""
       then null
       else (head result)._1;
}
