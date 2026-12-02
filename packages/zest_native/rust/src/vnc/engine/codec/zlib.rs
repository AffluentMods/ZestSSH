/*
Copyright (c) 2016  whitequark <whitequark@whitequark.org>
Permission is hereby granted, free of charge, to any
person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the
Software without restriction, including without
limitation the rights to use, copy, modify, merge,
publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software
is furnished to do so, subject to the following
conditions:
The above copyright notice and this permission notice
shall be included in all copies or substantial portions
of the Software.
THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF
ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED
TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT
SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
*/

use crate::vnc::engine::VncError;

/// Reads a rectangle's zlib stream, whose compressed bytes were all taken from the connection
/// before. Ours: whatever is wrong with the stream (not zlib, ended, too short for the
/// rectangle, bytes left over) is [VncError::InvalidImageData], the server's picture, and never
/// an I/O error. vnc-rs gave `std::io::Error`, which the session reads as the connection
/// failing, so a server's bad pixels were told to the person as a network fault.
pub struct ZlibReader<'a> {
    decompressor: flate2::Decompress,
    input: &'a [u8],
}

impl<'a> ZlibReader<'a> {
    pub fn new(decompressor: flate2::Decompress, input: &'a [u8]) -> ZlibReader<'a> {
        ZlibReader {
            decompressor,
            input,
        }
    }

    pub fn into_inner(self) -> Result<flate2::Decompress, VncError> {
        if self.input.is_empty() {
            Ok(self.decompressor)
        } else {
            // Bytes of the stream the rectangle did not need.
            Err(VncError::InvalidImageData)
        }
    }

    pub fn read_u8(&mut self) -> Result<u8, VncError> {
        let mut buf = [0; 1];
        self.read_exact(&mut buf)?;
        Ok(buf[0])
    }

    /// Fills [output] from the stream; a stream that gives less is refused.
    pub fn read_exact(&mut self, mut output: &mut [u8]) -> Result<(), VncError> {
        while !output.is_empty() {
            let produced = self.read(output)?;
            if produced == 0 {
                return Err(VncError::InvalidImageData);
            }
            output = &mut output[produced..];
        }
        Ok(())
    }

    fn read(&mut self, output: &mut [u8]) -> Result<usize, VncError> {
        let in_before = self.decompressor.total_in();
        let out_before = self.decompressor.total_out();
        let result =
            self.decompressor
                .decompress(self.input, output, flate2::FlushDecompress::None);
        let consumed = (self.decompressor.total_in() - in_before) as usize;
        let produced = (self.decompressor.total_out() - out_before) as usize;

        self.input = &self.input[consumed..];
        match result {
            Ok(flate2::Status::Ok) => Ok(produced),
            Ok(flate2::Status::BufError) => Ok(0),
            // Not a zlib stream, or one that ended: sessions keep theirs open.
            Err(_) | Ok(flate2::Status::StreamEnd) => Err(VncError::InvalidImageData),
        }
    }
}
