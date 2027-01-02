module Main (main) where
import Fields (fields)

main :: IO ()
main
  | fields "a,b" == ["a", "b"] = putStrLn "microhs-project-test OK"
  | otherwise = error "fields"
