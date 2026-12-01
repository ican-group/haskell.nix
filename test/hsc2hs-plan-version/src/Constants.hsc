module Constants where

#include <stdint.h>

int32Size :: Int
int32Size = #{size int32_t}

answer :: Int
answer = #{const 42}
