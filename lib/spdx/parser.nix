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

  simple-expression = choice [ license-ref
                               (chain [ idstring (string "+") ])
                               idstring
                             ];

  # A license, with or without an exception, or a parenthesized expression,
  # as a list of the licenses in it.  The exception is dropped.
  atom = choice [
    (s: let result = simple-expression s;
        in if result == []
           then []
           else let r = head result;
                    exception = chain [ (string " WITH ") idstring ] r._2;
                in [ (pair [ r._1 ]
                           (if exception == [] then r._2 else (head exception)._2)) ]
    )
    (s: let openParen = string "(" s;
        in if openParen == []
           then []
           else let result = compound-expression (head openParen)._2;
                in if result == []
                   then []
                   else let r = head result;
                            closeParen = string ")" r._2;
                        in if closeParen == []
                           then []
                           else [ (pair r._1 (head closeParen)._2) ])
  ];

  # Atoms joined by AND or OR, as a list of all their licenses.  Whether a
  # license is required (AND) or a choice (OR) is not kept.  When an operator
  # is not followed by an expression only the part before it is parsed.
  compound-expression = s:
    let result = atom s;
    in if result == []
       then []
       else let r = head result;
                operator = choice [ (string " AND ")
                                    (string " OR ")
                                  ]
                                  r._2;
                rest = if operator == []
                       then []
                       else compound-expression (head operator)._2;
            in if rest == []
               then result
               else let r' = head rest;
                    in [ (pair (r._1 ++ r'._1) r'._2) ];

  # The licenses in a whole license expression, or null when the string is
  # not one.
  licenses = s:
    let result = compound-expression s;
    in if result == [] || (head result)._2 != ""
       then null
       else (head result)._1;
}
