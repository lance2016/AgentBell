use std::io::{self, Read, Write};

/// The largest frame either side writes or accepts: 1 MiB.
pub const MAX_FRAME: usize = 1 << 20;

/// Writes one frame: a 4-byte big-endian length, then the payload.
pub fn write_frame(writer: &mut impl Write, payload: &[u8]) -> io::Result<()> {
    if payload.is_empty() || payload.len() > MAX_FRAME {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "frame length out of range",
        ));
    }
    let length = u32::try_from(payload.len()).expect("MAX_FRAME fits in u32");
    writer.write_all(&length.to_be_bytes())?;
    writer.write_all(payload)?;
    writer.flush()
}

/// Reads one frame, refusing an empty one or one over `MAX_FRAME`.
pub fn read_frame(reader: &mut impl Read) -> io::Result<Vec<u8>> {
    let mut length = [0u8; 4];
    reader.read_exact(&mut length)?;
    let length = u32::from_be_bytes(length) as usize;
    if length == 0 || length > MAX_FRAME {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "frame length out of range",
        ));
    }
    let mut payload = vec![0u8; length];
    reader.read_exact(&mut payload)?;
    Ok(payload)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip() {
        let mut buffer = Vec::new();
        write_frame(&mut buffer, b"hello").unwrap();
        assert_eq!(&buffer[..4], &[0, 0, 0, 5]);
        assert_eq!(read_frame(&mut buffer.as_slice()).unwrap(), b"hello");
    }

    #[test]
    fn refuses_empty_and_oversized() {
        assert!(write_frame(&mut Vec::new(), b"").is_err());
        assert!(write_frame(&mut Vec::new(), &vec![0; MAX_FRAME + 1]).is_err());
        assert!(read_frame(&mut [0u8, 0, 0, 0].as_slice()).is_err());
        let too_long = ((MAX_FRAME + 1) as u32).to_be_bytes();
        assert!(read_frame(&mut too_long.as_slice()).is_err());
    }

    #[test]
    fn short_payload_is_an_error() {
        assert!(read_frame(&mut [0u8, 0, 0, 9, 1, 2].as_slice()).is_err());
    }
}
