module Greeter (greeting) where

import Name (name)

greeting :: String
greeting = "Hello, " ++ name ++ "!"
